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
  Revisão de segurança da Fase 0.5 (o cliente simulado agora faz o que a biblioteca real faz: lê a sessão guardada a cada chamada,
  o signOut sem rede MANTÉM a sessão, eventos de sessão vão para as outras abas):
  A1     sair sem sinal (ou com o /logout pendurado) apaga a sessão do aparelho; quem abre depois vê a tela de entrada; a sessão é
         revogada no servidor quando a rede volta
  M4/B1  migração do formato antigo: a pendência é de quem a CRIOU no aparelho (a coordenadora), não do fiscal designado; autor
         indeterminado → "pendência antiga sem dono identificado" para a chefia do município decidir; ficha nunca confirmada fora
         da fila antiga não é apagada
  B5     erro da tela de entrada (sem dono) não vai com o próximo login; erro depois do logout é de quem saiu
  B6     outra aba entra com outro usuário: esta aba não envia a fila do anterior com o token novo (é reaberta com a sessão atual);
         logout no meio do envio das fotos: o resto não vai com a sessão de quem entrou depois
  B8     coordenação renomeada com edição pendente: "Manter a minha" grava a edição com a coordenação atual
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
    assert not C.chaves_de_sessao(page), ('A1: "Sair e manter" sem sinal deixou a sessão do fiscal no aparelho', C.chaves_de_sessao(page))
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


# ------------------------------------------------------------------------------------------------------------------- A1 (revisão)
def sair_sem_sinal(b, s):
    """revisão de segurança A1: a biblioteca real, sem rede, devolve erro no signOut e MANTÉM a sessão — o app tem de apagá-la sempre"""
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    token = page.evaluate("() => JSON.parse(localStorage.getItem('dfp_campo_auth_v2')).access_token")
    ctx.set_offline(True)
    C.nova_ficha(page, 'Sair Sem Sinal Ficticio Ltda', C.CNPJ_OK)
    C.sair(page, 'manter')
    assert page.is_visible('#loginScreen')
    assert not C.chaves_de_sessao(page), ('A1: sair sem sinal deixou a sessão guardada no aparelho', C.chaves_de_sessao(page))
    assert page.evaluate("() => window.__DFP_SESSAO__.revogacoesPendentes()") == 1
    ok('A1: "Sair e manter" SEM sinal apaga a sessão do aparelho (nenhuma chave dfp_campo_auth_v2*); a revogação no servidor fica pendente')
    n0 = len([c for c in C.chamadas() if c.get('logout') == token])
    ctx.set_offline(False)
    assert C.esperar(lambda: len([c for c in C.chamadas() if c.get('logout') == token]) > n0, 20), 'A1: a sessão tem de ser revogada no servidor quando a rede volta'
    assert C.esperar(lambda: page.evaluate("() => window.__DFP_SESSAO__.revogacoesPendentes()") == 0, 10)
    page.goto(C.R.APP_URL + '/index.html')
    page.wait_for_timeout(3000)
    assert page.is_visible('#loginScreen') and page.evaluate("() => window.__DFP_ARMAZ__.dono()") == '', \
        ('A1: quem abre o app depois, com internet, entrou como o usuário que saiu', page.evaluate("() => window.__DFP_ARMAZ__.dono()"))
    assert sql("select count(*) from dfp_demandas where razao_social = 'Sair Sem Sinal Ficticio Ltda'") == '0'
    ok('A1: com a rede de volta, a sessão é revogada no servidor e quem abre o app vê a tela de entrada (não entra como quem saiu)')
    # sinal fraco: o /logout do servidor "aceita e não responde" — a saída não espera os 15 s e a sessão sai do aparelho do mesmo jeito
    C.entrar(page, 'u_fiscal2', goto=False)
    presos = []
    preso = lambda r: presos.append(r)   # noqa: E731
    ctx.route('**/auth/logout', preso)
    t0 = time.time()
    C.sair(page)
    dt = time.time() - t0
    assert presos, 'o /logout tinha de ficar pendurado'
    assert dt < 8, ('A1: a saída ficou presa esperando o servidor', dt)
    assert not C.chaves_de_sessao(page), ('A1: com o /logout pendurado a sessão ficou no aparelho', C.chaves_de_sessao(page))
    ctx.unroute('**/auth/logout', preso)
    ok(f'A1: sinal fraco (servidor não responde ao /logout) — a saída termina em {dt:.1f} s e a sessão sai do aparelho do mesmo jeito')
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


def _dem_antiga(id_, fiscal, razao, **k):
    return {'id': id_, 'status': 'Em atendimento', 'prioridade': 'Normal', 'fiscalId': fiscal, 'coord': 'Licenciamento',
            'obsCoord': '', 'dataCriacao': HOJE, 'data': HOJE, 'horario': '09:00', 'canal': 'Fisc. de Ofício',
            'tipoAcao': '1ª Diligência', 'referencia': '', 'razaoSocial': razao, 'endereco': 'Rua do Formato Antigo, 9',
            'bairro': 'Centro', 'cnpj': '', 'irregularidades': 'Ficha guardada pela versão 2.14.0', 'relatorio': '',
            'fotos': [], 'docsFiscais': [], 'validacaoStatus': 'Pendente', 'numeroFicha': '', **k}


def _semear_formato_antigo(page, antigo, fila):
    page.goto(C.R.APP_URL + '/index.html')
    page.evaluate("""([e, f]) => { localStorage.setItem('dfp_campo_estado_v2', JSON.stringify(e)); localStorage.setItem('dfp_campo_offline_queue_v1', JSON.stringify(f)); }""",
                  [antigo, fila])
    page.reload()


def _isolados(page):
    return {x['servidor']: x['fichas'] for x in page.evaluate("() => window.__DFP_ARMAZ__.isolados()")}


def _fila_modal(page):
    page.click('#syncStatusPill')
    page.wait_for_selector('#modalSyncQueue:not(.hidden)')
    page.wait_for_timeout(500)
    return page.inner_text('#modalSyncQueue')


def migracao_formato_antigo(b, s):
    """aparelho com o formato ANTIGO cheio: pendências de 3 servidores (2 municípios), uma nunca confirmada FORA da fila antiga (B1),
    cópia de cache e id órfão. Último usuário do formato antigo: o fiscal u_fiscal2 (revisão de segurança M4: o dono é quem fez a
    pendência no aparelho; as fichas de OUTROS fiscais que estavam ali não têm autor identificável)"""
    antigo = {'currentUserId': 'u_fiscal2', 'currentTab': 'minhas-demandas', 'coordenacoes': ['Licenciamento'],
              'users': [{'id': 'u_fiscal2', 'nome': 'FISCAL DOIS E2E', 'role': 'fiscal', 'coord': 'Licenciamento', 'matricula': '1.444.444-4'}],
              'demandas': [_dem_antiga('d_leg_a', 'u_fiscal', 'Legado Fiscal Um Ltda'), _dem_antiga('d_leg_b', 'u_t2_fiscal', 'Legado Outro Municipio Ltda'),
                           _dem_antiga('d_leg_c', 'u_fiscal2', 'Legado Fiscal Dois Ltda'), _dem_antiga('d_leg_d', 'u_fiscal', 'Legado Cache Antigo Ltda', _versao=3),
                           _dem_antiga('d_leg_e', 'u_fiscal2', 'Legado Fora Da Fila Ltda')]}
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    _semear_formato_antigo(page, antigo, ['d_leg_a', 'd_leg_b', 'd_leg_c', 'd_leg_orfa'])
    # 1º a entrar: um TERCEIRO (coordenador de outro município)
    C.entrar(page, 'u_t2_coord', goto=False)
    C.disparar_sync(page)
    page.wait_for_timeout(3000)
    assert 'Legado' not in page.inner_text('body'), 'MIGRAÇÃO: ficha do formato antigo apareceu para terceiro'
    assert sql("select count(*) from dfp_demandas where id like 'd_leg_%'") == '0', sql("select id || '|' || tenant_id from dfp_demandas where id like 'd_leg_%'")
    leg = page.evaluate("() => [localStorage.getItem('dfp_campo_estado_v2'), localStorage.getItem('dfp_campo_offline_queue_v1')]")
    assert leg == [None, None], 'o formato antigo é repartido na 1ª entrada (nada fica no formato que todos leem)'
    iso = _isolados(page)
    assert iso == {'u_fiscal2': 2, '_sem_dono': 2}, ('M4/B1: as do último usuário (inclusive a nunca confirmada fora da fila) ficam com ele; '
                                                    'as de outros fiscais, sem autor identificável, ficam SEM DONO (não com o fiscal designado)', iso)
    ok('MIGRAÇÃO (M4/B1): na 1ª entrada (de um terceiro) nada aparece nem é enviado; as pendências do último usuário — inclusive a nunca '
       'confirmada que estava FORA da fila antiga — ficam isoladas para ele; as de outros fiscais ficam "sem dono identificado"')
    # a chefia do município da ficha (e só ela) vê a pendência sem dono e decide
    txt = _fila_modal(page)
    assert 'Pendência antiga sem dono identificado' in txt and 'Legado Outro Municipio' in txt and 'Legado Fiscal Um' not in txt and 'Legado Fiscal Dois' not in txt, txt[:600]
    page.click('[data-sem-dono-acao="entregar"][data-sem-dono-id="d_leg_b"]')
    page.wait_for_timeout(600)
    assert 'Legado Outro Municipio' not in page.inner_text('#modalSyncQueue')
    page.click('#btnFecharSyncModal')
    assert _isolados(page) == {'u_fiscal2': 2, '_sem_dono': 1, 'u_t2_fiscal': 1}, _isolados(page)
    assert sql("select count(*) from dfp_auditoria where acao = 'MIGRACAO_PENDENCIA_SEM_DONO' and entidade_id = 'd_leg_b'") == '1'
    ok('MIGRAÇÃO (M4): a chefia do município da ficha vê a "pendência antiga sem dono identificado" (a de Niterói não) e a entrega ao fiscal '
       'designado — decisão registrada na auditoria')
    C.sair(page)
    C.entrar(page, 'u_fiscal')
    C.disparar_sync(page)
    page.wait_for_timeout(2500)
    assert 'Legado' not in page.inner_text('body') and sql("select count(*) from dfp_demandas where id like 'd_leg_%'") == '0'
    assert 'Legado' not in _fila_modal(page)
    page.click('#btnFecharSyncModal')
    ok('MIGRAÇÃO (M4): o fiscal designado NÃO recebe sozinho a pendência sem autor identificado (nunca é gravada com a autoria dele)')
    C.sair(page)
    C.entrar(page, 'u_coord')
    txt = _fila_modal(page)
    assert 'Legado Fiscal Um' in txt and 'Legado Outro Municipio' not in txt, txt[:600]
    page.click('[data-sem-dono-acao="assumir"][data-sem-dono-id="d_leg_a"]')
    page.click('#btnFecharSyncModal')
    C.disparar_sync(page)
    r = C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = 'd_leg_a'"), 30)
    assert r == 'niteroi-rj|u_fiscal|u_coord', ('M4: a pendência assumida vai com a sessão (e a autoria) de quem decidiu', r)
    ok('MIGRAÇÃO (M4): a coordenadora de Niterói assume a pendência sem dono — gravada no município com a autoria DELA (fiscal designado mantido)')
    C.sair(page)
    C.entrar(page, 'u_t2_fiscal')
    assert C.esperar(lambda: sql("select tenant_id || '|' || fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = 'd_leg_b'"), 30) == 'cidade-teste-sp|u_t2_fiscal|u_t2_fiscal'
    C.sair(page)
    C.entrar(page, 'u_fiscal2')
    assert C.esperar(lambda: sql("select string_agg(id || '|' || tenant_id || '|' || coalesce(atualizado_por, ''), ';' order by id) from dfp_demandas where id in ('d_leg_c', 'd_leg_e')"), 30) \
        == 'd_leg_c|niteroi-rj|u_fiscal2;d_leg_e|niteroi-rj|u_fiscal2', sql("select string_agg(id, ';') from dfp_demandas where id like 'd_leg_%'")
    assert C.esperar(lambda: _isolados(page) == {}, 10), _isolados(page)
    assert sql("select count(*) from dfp_demandas where id = 'd_leg_d'") == '0', 'cópia de cache (já sincronizada) não é reenviada'
    ok('MIGRAÇÃO (B1): cada pendência chega ao banco com a autoria de quem a fez (a nunca confirmada fora da fila também); nada não '
       'enviado foi apagado; a cópia de cache não é reenviada')
    ctx.close()


def migracao_pendencia_da_chefia(b, s):
    """revisão de segurança M4: no aparelho da coordenadora, a ficha que ELA criou para o fiscal X (pendente no formato 2.14.0) é dela —
    se X entrar antes nesse aparelho, não a vê nem a grava com a autoria dele; quando ela entra, a ficha sobe com a autoria dela"""
    antigo = {'currentUserId': 'u_coord', 'currentTab': 'distribuicao', 'coordenacoes': ['Licenciamento'], 'users': [],
              'demandas': [_dem_antiga('d_chefia_a', 'u_fiscal', 'Distribuida Pela Chefia Ltda', status='Cadastrada', obsCoord='Prioridade da chefia')]}
    ctx = C.contexto(b, 1280, 800)
    page = C.pagina(ctx, s.erros)
    _semear_formato_antigo(page, antigo, ['d_chefia_a'])
    C.entrar(page, 'u_fiscal', goto=False)
    C.disparar_sync(page)
    page.wait_for_timeout(3000)
    assert 'Distribuida Pela Chefia' not in page.inner_text('body') and 'Distribuida Pela Chefia' not in _fila_modal(page), \
        'M4: a ficha que a COORDENADORA criou apareceu para o fiscal designado (dono = fiscalId)'
    page.click('#btnFecharSyncModal')
    assert sql("select count(*) from dfp_demandas where id = 'd_chefia_a'") == '0', \
        ('M4: a ficha criada pela coordenadora foi gravada com a autoria do fiscal designado', sql("select coalesce(criado_por,'') || '|' || coalesce(atualizado_por,'') from dfp_demandas where id = 'd_chefia_a'"))
    ok('MIGRAÇÃO (M4): o fiscal designado entra primeiro no aparelho da coordenadora — não vê nem grava a ficha que ELA criou para ele')
    C.sair(page)
    C.entrar(page, 'u_coord')
    r = C.esperar(lambda: sql("select coalesce(criado_por,'') || '|' || coalesce(atualizado_por,'') || '|' || fiscal_id from dfp_demandas where id = 'd_chefia_a'"), 30)
    assert r == 'u_coord|u_coord|u_fiscal', ('M4: a ficha tem de subir com a autoria de quem a criou (a coordenadora)', r)
    trilha = sql("select string_agg(acao || ' por ' || coalesce(servidor_id, '?'), '; ' order by id) from dfp_auditoria where entidade_id = 'd_chefia_a'")
    assert 'u_fiscal' not in trilha.replace('u_fiscal2', ''), trilha
    assert C.ficha_local(page, 'Distribuida Pela Chefia Ltda'), 'a ficha que ela criou tem de estar no aparelho dela'
    page.evaluate("() => { const e = [...document.querySelectorAll('[data-tab=\"repositorio\"]')].find((x) => x.offsetParent !== null); if (e) e.click(); }")
    page.wait_for_selector('[data-repo-view="d_chefia_a"]', timeout=10000)
    ok('MIGRAÇÃO (M4): a coordenadora entra e a ficha que ela criou aparece para ela e sobe com a autoria DELA (trilha sem o fiscal)')
    ctx.close()
    # B1: ficha do fiscal u_fiscal2 NUNCA confirmada (sem versão do servidor) e fora da fila antiga; quem entra primeiro é outro fiscal
    antigo = {'currentUserId': 'u_fiscal2', 'currentTab': 'minhas-demandas', 'coordenacoes': ['Licenciamento'],
              'users': [{'id': 'u_fiscal2', 'nome': 'FISCAL DOIS E2E', 'role': 'fiscal', 'coord': 'Licenciamento'}],
              'demandas': [_dem_antiga('d_semfila', 'u_fiscal2', 'Nunca Enviada Fora Da Fila Ltda')]}
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    _semear_formato_antigo(page, antigo, [])
    C.entrar(page, 'u_fiscal', goto=False)
    page.wait_for_timeout(2000)
    assert 'Nunca Enviada' not in page.inner_text('body')
    assert _isolados(page) == {'u_fiscal2': 1}, ('B1: a ficha nunca confirmada que estava fora da fila antiga foi APAGADA na migração', _isolados(page))
    C.sair(page)
    C.entrar(page, 'u_fiscal2')
    C.disparar_sync(page)
    assert C.esperar(lambda: sql("select tenant_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = 'd_semfila'") == 'niteroi-rj|u_fiscal2', 30)
    ok('MIGRAÇÃO (B1): a ficha nunca confirmada FORA da fila antiga não é apagada — fica isolada para o dono e sobe quando ele entra')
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
    # v2.14.2: fichas concluídas antes da assinatura do relatório (as concluídas depois só são validadas depois de assinadas —
    # run_assinatura_relatorio); aqui o que se testa é a validação/devolução de sempre
    C.ficha_anterior_a_assinatura('d_val_ok')
    C.ficha_anterior_a_assinatura('d_val_ajuste')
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
    pela sessão). Revisão de segurança B5: o erro da tela de entrada de um app recém-aberto (sem dono) NÃO vai com o próximo login
    (é descartado); o erro registrado depois de um logout é de quem acabou de sair e só vai com a sessão dele"""
    if sql("select count(*) from pg_proc where proname = 'dfp_registrar_erro_cliente'") == '0':
        print('  (banco sem a RPC da telemetria: cenário pulado)')
        return
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    page.goto(C.R.APP_URL + '/index.html')
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('tela_entrada', 'erro de teste na tela de entrada')")
    C.entrar(page, 'u_fiscal2', goto=False)
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(2500)
    assert sql("select count(*) from dfp_erros_cliente where mensagem like 'erro de teste na tela de entrada%'") == '0', \
        ('B5: o erro da tela de entrada (sem dono) foi enviado com a sessão de quem entrou depois',
         sql("select tenant_id || '|' || servidor_id from dfp_erros_cliente where mensagem like 'erro de teste na tela de entrada%'"))
    assert not any(x.get('codigo') == 'tela_entrada' for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()"))
    ok('telemetria (B5): erro sem dono (tela de entrada do app recém-aberto) não fica guardado nem vai com o próximo login')
    caiu = lambda r: r.abort('connectionfailed')   # noqa: E731
    page.route('**/rpc/dfp_registrar_erro_cliente', caiu)
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('so_do_fiscal', 'erro de teste so do fiscal de Niteroi')")
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(800)
    assert any(x.get('codigo') == 'so_do_fiscal' for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()"))
    C.sair(page)
    # erro DEPOIS da saída (ex.: uma gravação do fiscal que falhou depois do logout): é do fiscal que saiu
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('depois_da_saida', 'erro de teste depois da saida do fiscal')")
    page.unroute('**/rpc/dfp_registrar_erro_cliente', caiu)
    C.entrar(page, 'u_t2_coord', goto=False)
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(2500)
    vazou = sql("select coalesce(string_agg(tenant_id || '|' || servidor_id || '|' || mensagem, '; '), '') from dfp_erros_cliente where mensagem like 'erro de teste so do fiscal%' or mensagem like 'erro de teste depois da saida%'")
    assert vazou == '', ('APP-CONF-1/B5: erro do fiscal de Niterói enviado com a sessão do coordenador de outro município', vazou)
    # reconferência (N5): o dono do erro é fixado na captura e, no envio, o de outro dono (o usuário anterior) é DESCARTADO
    assert not ({'so_do_fiscal', 'depois_da_saida'} & {x.get('codigo') for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()")})
    C.sair(page)
    C.entrar(page, 'u_fiscal2', goto=False)
    page.evaluate("() => window.__DFP_TELEMETRIA__.registrar('com_o_fiscal', 'erro de teste com o fiscal conectado')")
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    assert C.esperar(lambda: sql("select string_agg(distinct tenant_id || '|' || servidor_id, ';') from dfp_erros_cliente where mensagem like 'erro de teste com o fiscal%'") == 'niteroi-rj|u_fiscal2', 20)
    assert sql("select count(*) from dfp_erros_cliente where mensagem like 'erro de teste so do fiscal%' or mensagem like 'erro de teste depois da saida%'") == '0'
    assert '_dono' not in sql("select coalesce(string_agg(mensagem, ' '), '') from dfp_erros_cliente")
    ok('telemetria (B5/N5): o erro de um usuário — inclusive o registrado depois que ele saiu — nunca vai com a sessão de OUTRO (no envio '
       'com outra sessão é descartado); o erro do usuário conectado vai com a sessão dele')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- B6 (revisão)
def _sessao_pela_ponte(uid):
    """sessão do Auth (simulado) de outro usuário, como a que outra aba gravaria no armazenamento do aparelho"""
    import urllib.request
    r = urllib.request.urlopen(urllib.request.Request(C.R.PONTE_URL + '/auth/password', data=json.dumps({'email': C.EMAIL[uid], 'password': C.SENHA[uid]}).encode(),
                                                      method='POST'))
    return json.loads(r.read())['session']


def sessao_outra_aba(b, s):
    """revisão de segurança B6: o armazenamento do navegador é o mesmo para todas as abas. (1) o fiscal sai numa 2ª aba e a coordenadora
    entra nela; (2) a sessão do aparelho é trocada por outra conta. A aba antiga não pode enviar a fila do fiscal com o token novo"""
    ctx = C.contexto(b)
    p1 = C.pagina(ctx, s.erros)
    C.entrar(p1, 'u_fiscal')
    bloqueio = {'ativo': True}
    bloquear = lambda r: r.abort('connectionfailed') if bloqueio['ativo'] else r.continue_()   # noqa: E731
    p1.route('**/rpc/dfp_salvar_demanda', bloquear)
    C.nova_ficha(p1, 'Aba Antiga Ficticia Ltda', C.CNPJ_OK)
    d = C.ficha_local(p1, 'Aba Antiga Ficticia Ltda')
    assert d and d['id'] in C.fila(p1)
    # (1) 2ª aba: abre com a mesma sessão; o fiscal sai nela ("manter") e a coordenadora (mesmo município) entra nela
    p2 = C.pagina(ctx, s.erros)
    p2.route('**/rpc/dfp_salvar_demanda', bloquear)
    p2.goto(C.R.APP_URL + '/index.html')
    p2.wait_for_selector('#loginScreen', state='hidden', timeout=20000)
    p2.wait_for_timeout(1500)
    C.sair(p2, 'manter')
    C.entrar(p2, 'u_coord', goto=False)
    bloqueio['ativo'] = False
    for pg in (p1, p2):
        try:
            pg.evaluate("() => window.dispatchEvent(new Event('online'))")
        except Exception:  # noqa: BLE001 — a aba antiga pode estar sendo reaberta
            pass
    p2.wait_for_timeout(4000)
    r = sql("select coalesce(string_agg(fiscal_id || '|' || coalesce(atualizado_por, ''), ';'), '') from dfp_demandas where razao_social = 'Aba Antiga Ficticia Ltda'")
    assert r == '', ('B6: a aba antiga enviou a ficha do fiscal com a sessão de quem entrou na outra aba', r)
    p1.wait_for_load_state()
    assert C.esperar(lambda: p1.evaluate("() => window.__DFP_ARMAZ__ ? window.__DFP_ARMAZ__.dono() : 'x'") == '', 15), \
        ('B6: a aba antiga continuou na partição do fiscal depois que ele saiu na outra aba', p1.evaluate("() => window.__DFP_ARMAZ__ ? window.__DFP_ARMAZ__.dono() : 'x'"))
    assert 'Aba Antiga' not in p1.inner_text('body')
    ok('B6: o fiscal sai numa 2ª aba e a coordenadora entra nela — a aba antiga para (sai da partição dele) e NÃO envia a fila do fiscal '
       'com o token da coordenadora')
    C.sair(p2)
    C.entrar(p2, 'u_fiscal', goto=False)
    assert C.esperar(lambda: sql("select fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where razao_social = 'Aba Antiga Ficticia Ltda'"), 30) == 'u_fiscal|u_fiscal'
    ok('B6: a ficha guardada na partição do fiscal sobe com a sessão e a autoria DELE quando ele volta')
    ctx.close()
    # (2) a sessão do aparelho é trocada por OUTRA conta (outra aba entrou com outro usuário)
    ctx = C.contexto(b)
    q1 = C.pagina(ctx, s.erros)
    C.entrar(q1, 'u_fiscal2')
    bloqueio['ativo'] = True
    q1.route('**/rpc/dfp_salvar_demanda', bloquear)
    C.nova_ficha(q1, 'Aba Trocada Ficticia Ltda', C.CNPJ_OK)
    assert (C.ficha_local(q1, 'Aba Trocada Ficticia Ltda') or {}).get('id') in C.fila(q1)
    q2 = ctx.new_page()
    q2.goto(C.R.APP_URL + '/data/faq.json')   # mesma origem, sem abrir o app: só grava a sessão de outra conta, como outra aba faria
    q2.evaluate("(x) => localStorage.setItem('dfp_campo_auth_v2', JSON.stringify(x))", _sessao_pela_ponte('u_coord'))
    bloqueio['ativo'] = False
    try:
        q1.evaluate("() => window.dispatchEvent(new Event('online'))")
    except Exception:  # noqa: BLE001
        pass
    q2.wait_for_timeout(4000)
    r = sql("select coalesce(string_agg(fiscal_id || '|' || coalesce(atualizado_por, ''), ';'), '') from dfp_demandas where razao_social = 'Aba Trocada Ficticia Ltda'")
    assert r == '', ('B6: a aba enviou a fila do fiscal com a sessão de outra conta', r)
    q1.wait_for_load_state()
    assert C.esperar(lambda: q1.evaluate("() => window.__DFP_ARMAZ__ ? window.__DFP_ARMAZ__.dono() : ''") == 'niteroi-rj:u_coord', 15), \
        q1.evaluate("() => window.__DFP_ARMAZ__ ? window.__DFP_ARMAZ__.dono() : ''")
    assert 'Aba Trocada' not in q1.inner_text('body')
    ok('B6: a sessão do aparelho troca para outra conta — a aba para os envios do fiscal e é reaberta com a sessão atual (sem a ficha dele)')
    C.sair(q1)
    C.entrar(q1, 'u_fiscal2', goto=False)
    assert C.esperar(lambda: sql("select fiscal_id || '|' || coalesce(atualizado_por, '') from dfp_demandas where razao_social = 'Aba Trocada Ficticia Ltda'"), 30) == 'u_fiscal2|u_fiscal2'
    ctx.close()


def sessao_trocada_no_meio_do_envio(b, s):
    """revisão de segurança B6: o envio das fotos de uma ficha ainda está no ar quando o fiscal sai e outra pessoa entra no mesmo app —
    o resto do envio (fotos e ficha) não pode sair com a sessão de quem entrou"""
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal')
    C.nova_ficha(page, 'Envio No Meio Ficticio Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Envio No Meio Ficticio Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    v0 = sql(f"select versao from dfp_demandas where id = '{did}'")
    # sinal ruim: cada envio de foto leva 6 s
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.fetch = async (u, o) => {
        if (String(u && u.url ? u.url : u).includes('/storage/upload')) await new Promise((r) => setTimeout(r, 6000));
        return f0(u, o); }; }""")
    foto = C.foto_jpeg(page, 800, 600, 7)
    page.set_input_files('#inputFotosDiligencia', files=[{'name': 'f1.jpg', 'mimeType': 'image/jpeg', 'buffer': foto},
                                                         {'name': 'f2.jpg', 'mimeType': 'image/jpeg', 'buffer': C.foto_jpeg(page, 800, 600, 8)}])
    page.wait_for_function("() => [...document.querySelectorAll('#toastContainer > div')].some(t => /comprimida/.test(t.textContent))", timeout=60000)
    page.wait_for_timeout(500)
    C.sair(page, 'manter')
    C.entrar(page, 'u_coord', goto=False)
    page.wait_for_timeout(14000)   # o envio das fotos (6 s cada) termina com a coordenadora já conectada
    r = sql(f"select versao || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = '{did}'")
    assert r == f'{v0}|u_fiscal', ('B6: o envio que estava no ar terminou com a sessão de quem entrou depois (autoria trocada)', r)
    donos = sql(f"select coalesce(string_agg(distinct coalesce(owner_id, ''), ','), '') from storage.objects where name like '%/{did}/%'")
    assert C.auth_uid('u_coord') not in donos, ('B6: foto do fiscal enviada com a sessão da coordenadora', donos)
    ok('B6: logout no meio do envio das fotos — o resto (fotos e ficha) não sai com a sessão de quem entrou depois')
    C.sair(page)
    C.entrar(page, 'u_fiscal', goto=False)
    C.disparar_sync(page)
    assert C.esperar(lambda: sql(f"select jsonb_array_length(coalesce(payload->'fotos', '[]')) || '|' || coalesce(atualizado_por, '') from dfp_demandas where id = '{did}'") == '2|u_fiscal', 60)
    ok('B6: quando o fiscal volta, as fotos e a ficha sobem com a sessão dele')
    ctx.close()


# ------------------------------------------------------------------------------------------------------------------- B8 (revisão)
def coordenacao_renomeada(b, s):
    """revisão de segurança B8: a administração renomeia a coordenação da ficha enquanto o fiscal tem uma edição pendente no aparelho;
    "Manter a minha" era recusado (o nome antigo não existe mais) e a edição só saía descartando"""
    ctx = C.contexto(b, 360, 740)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Coordenacao Renomeada Ltda', C.CNPJ_OK)
    did = C.esperar(lambda: sql("select id from dfp_demandas where razao_social = 'Coordenacao Renomeada Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    try:
        ctx.set_offline(True)
        page.fill('#fvIrregularidades', 'Edição de campo feita sem sinal, antes da renomeação')
        page.click('#btnSalvarRascunho')
        page.wait_for_timeout(800)
        r = C.rpc_como('u_admin', 'dfp_admin_salvar_coordenacao', {'p_nome': 'Licenciamento Urbano', 'p_nome_antigo': 'Licenciamento'})
        assert (r.get('data') or {}).get('status') == 'ok', r
        ctx.set_offline(False)
        C.disparar_sync(page)
        assert C.esperar(lambda: (C.ficha_local(page, 'Coordenacao Renomeada Ltda') or {}).get('_conflito'), 20), 'a renomeação muda a versão da ficha no servidor'
        page.click('#syncStatusPill')
        page.wait_for_selector('#modalSyncQueue:not(.hidden)')
        page.wait_for_selector(f'[data-keep-local="{did}"]', timeout=10000)
        sel = page.locator(f'[data-coord-ficha="{did}"]')
        seletor = sel.input_value() if sel.count() else None   # a coordenação que vai com "Manter a minha" (a atual, por padrão)
        page.click(f'[data-keep-local="{did}"]')
        r = C.esperar(lambda: sql(f"select coordenacao || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{did}' and payload->>'irregularidades' like 'Edição de campo%'"), 15)
        assert r == 'Licenciamento Urbano|Edição de campo feita sem sinal, antes da renomeação', \
            ('B8: "Manter a minha" tem de gravar a edição de campo com a coordenação atual', r, C.toasts(page), (C.ficha_local(page, 'Coordenacao Renomeada Ltda') or {}).get('_erroSync'))
        assert C.esperar(lambda: did not in C.fila(page), 10)
        d = C.ficha_local(page, 'Coordenacao Renomeada Ltda')
        assert not d.get('_conflito') and not d.get('_erroSync'), d
        assert seletor == 'Licenciamento Urbano', ('a escolha da coordenação aparece no conflito, com a atual do servidor sugerida', seletor)
        ok('B8: coordenação renomeada com edição pendente — "Manter a minha" grava a edição com a coordenação atual (nada da edição se perde)')
    finally:
        ctx.set_offline(False)
        C.rpc_como('u_admin', 'dfp_admin_salvar_coordenacao', {'p_nome': 'Licenciamento', 'p_nome_antigo': 'Licenciamento Urbano'})
    ctx.close()


def coordenador_outra_coordenacao(b, s):
    """reconferência 4 (I16): o COORDENADOR tem uma edição pendente de uma ficha da coordenação dele (criada pelo fiscal) e, no conflito
    da renomeação, escolhe OUTRA coordenação em "Manter a minha". O banco recusa (RLS: levar a ficha para outra coordenação é com a
    direção ou a administração) — a regra está certa, mas a fila mostrava o erro cru ("new row violates row-level security policy").
    Agora a fila explica, oferece a coordenação atual da ficha primeiro, e gravar com ela salva a edição (nada fica preso sem explicação)"""
    RAZAO, FID = 'Coordenador Outra Coordenacao Ficticia Ltda', 'd_i16_outra_coord_1'
    p = {'id': FID, 'status': 'Em atendimento', 'razaoSocial': RAZAO, 'endereco': 'Rua Fictícia da Coordenação, 16', 'bairro': 'Centro',
         'irregularidades': 'Mesas no passeio', 'coord': 'Licenciamento', 'fiscalId': 'u_fiscal2', 'dataCriacao': HOJE, 'data': HOJE,
         'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'prioridade': 'Normal', 'validacaoStatus': 'Pendente', 'fotos': [], 'docsFiscais': []}
    r = C.rpc_como('u_fiscal2', 'dfp_salvar_demanda', {'p_demanda': p})
    assert (r.get('data') or {}).get('status') == 'ok', r
    assert sql(f"select criado_por || '|' || coordenacao from dfp_demandas where id = '{FID}'") == 'u_fiscal2|Licenciamento'
    ctx = C.contexto(b, 1280, 860)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_coord')
    C.ir_aba(page, 'distribuicao')
    if page.is_visible('#pgVerLista'):
        page.click('#pgVerLista')
    page.wait_for_selector(f'#distLista [data-open-ficha="{FID}"]', timeout=15000)
    page.click(f'#distLista [data-open-ficha="{FID}"]')
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    try:
        ctx.set_offline(True)
        page.fill('#fvIrregularidades', 'Edição do coordenador feita sem sinal')
        page.click('#btnSalvarRascunho')
        page.wait_for_timeout(800)
        assert FID in C.fila(page), C.fila(page)
        r = C.rpc_como('u_admin', 'dfp_admin_salvar_coordenacao', {'p_nome': 'Licenciamento Urbano', 'p_nome_antigo': 'Licenciamento'})
        assert (r.get('data') or {}).get('status') == 'ok', r
        ctx.set_offline(False)
        C.disparar_sync(page)
        assert C.esperar(lambda: (C.ficha_local(page, RAZAO) or {}).get('_conflito'), 20), 'a renomeação muda a versão da ficha no servidor'
        page.click('#syncStatusPill')
        page.wait_for_selector('#modalSyncQueue:not(.hidden)')
        page.wait_for_selector(f'[data-keep-local="{FID}"]', timeout=10000)
        sel = f'[data-coord-ficha="{FID}"]'
        opcoes = page.eval_on_selector(sel, '(s) => [...s.options].map((o) => o.value)')
        assert opcoes[0] == 'Licenciamento Urbano' and 'Inteligência e Atendimento' in opcoes, opcoes
        page.select_option(sel, 'Inteligência e Atendimento')   # a chefia escolhe outra coordenação
        page.click(f'[data-keep-local="{FID}"]')
        assert C.esperar(lambda: (C.ficha_local(page, RAZAO) or {}).get('_erroSync'), 15), C.ficha_local(page, RAZAO)
        page.wait_for_timeout(600)
        erro = C.ficha_local(page, RAZAO).get('_erroSync')
        txt = page.inner_text('#modalSyncQueue')
        avisos = ' | '.join(C.toasts(page))
        assert 'row-level security' not in txt and 'row-level security' not in avisos and 'row-level security' not in erro, \
            ('I16: o erro cru da RLS chegou à tela do coordenador', erro, avisos)
        assert ('Levar a ficha para outra coordenação é com a direção ou a administração' in erro
                and '“Inteligência e Atendimento”' in erro and '“Licenciamento Urbano”' in erro and erro in txt), (erro, txt[:800])
        assert sql(f"select coordenacao || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{FID}'") == 'Licenciamento Urbano|Mesas no passeio'
        # não fica preso: a escolha volta com a coordenação atual da ficha primeiro; gravar com ela salva a edição
        page.wait_for_selector(f'[data-keep-local="{FID}"]', timeout=5000)
        assert page.eval_on_selector(sel, '(s) => s.value') == 'Licenciamento Urbano'
        page.click(f'[data-keep-local="{FID}"]')
        r = C.esperar(lambda: sql(f"select coordenacao || '|' || (payload->>'irregularidades') from dfp_demandas where id = '{FID}' "
                                  "and payload->>'irregularidades' like 'Edição do coordenador%'"), 15)
        assert r == 'Licenciamento Urbano|Edição do coordenador feita sem sinal', (r, C.ficha_local(page, RAZAO).get('_erroSync'))
        assert C.esperar(lambda: FID not in C.fila(page), 10), C.fila(page)
        d = C.ficha_local(page, RAZAO)
        assert not d.get('_conflito') and not d.get('_erroSync'), d
        ok('I16 (4ª revisão): o coordenador que tenta levar a ficha para outra coordenação vê "levar a ficha para outra coordenação é com a '
           'direção ou a administração" (não o erro cru da RLS); a fila oferece a coordenação atual primeiro e gravar com ela salva a edição')
    finally:
        ctx.set_offline(False)
        C.rpc_como('u_admin', 'dfp_admin_salvar_coordenacao', {'p_nome': 'Licenciamento', 'p_nome_antigo': 'Licenciamento Urbano'})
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


# ------------------------------------------------------------------------------------------------------------------- reconferência (2ª revisão)
# id de ficha com aspas gravado DIRETO pela API (REST) — reconferência N1 (exp2/e16_xss_id.py, e16b_xss_id_fiscal.py)
XSS_ID = 'd_1"><img src=x onerror="window.__xss=(window.__xss||0)+1">'
XSS_RAZAO = 'Loja Teste XSS Ficticia Ltda'
XSS_JS = "() => ({ xss: window.__xss || 0, img: document.querySelectorAll('img[onerror]').length })"


def _sub(uid):
    return sql(f"select auth_user_id from dfp_servidores where id = '{uid}'") or C.auth_uid(uid)


def _como_rest(uid, comando):
    """o mesmo que um POST/PATCH em /rest/v1 com o token de uid: papel authenticated + RLS + gatilhos (não passa pela RPC)"""
    import subprocess
    script = (f"begin; set local role authenticated; select set_config('request.jwt.claim.sub', '{_sub(uid)}', true);\n{comando};\ncommit;\n")
    p = subprocess.run(C.R.PSQL + ['-d', C.R.DB], input=script, capture_output=True, text=True)
    return p.returncode == 0, p.stderr.strip()[-300:]


def _semear_ficha_maliciosa(fiscal='u_fiscal2', autor='u_fiscal2'):
    """grava a ficha com id malicioso pela API, como o fiscal (a política de inserção deixa: a ficha é dele). Se o banco já recusa o
    formato do id (correção da equipe do banco, em paralelo), a ficha entra como DADO ANTIGO — gravado antes da restrição (que fica
    valendo para o resto): o app tem de se proteger mesmo assim"""
    payload = json.dumps({'id': XSS_ID, 'fiscalId': fiscal, 'coord': 'Licenciamento', 'status': 'Cadastrada', 'razaoSocial': XSS_RAZAO,
                          'endereco': 'Rua Fictícia do Teste, 1', 'bairro': 'Centro', 'dataCriacao': HOJE, 'data': HOJE, 'canal': 'Fisc. de Ofício',
                          'tipoAcao': '1ª Diligência', 'prioridade': 'Normal', 'validacaoStatus': 'Pendente', 'fotos': [], 'docsFiscais': []}, ensure_ascii=False)
    ins = (f"insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, razao_social, payload) values ($i${XSS_ID}$i$, "
           f"'niteroi-rj', '{fiscal}', 'Licenciamento', 'Cadastrada', '{XSS_RAZAO}', $j${payload}$j$::jsonb)")
    ok_rest, erro = _como_rest(autor, ins)
    if ok_rest:
        return 'gravada pela API (REST) como o fiscal'
    # dado antigo: restrições de formato do id (CHECK) suspensas só para esta linha; gatilhos não rodam (session_replication_role)
    defs = sql("select coalesce(string_agg(conname || '§' || pg_get_constraintdef(oid), '¶'), '') from pg_constraint "
               "where conrelid = 'public.dfp_demandas'::regclass and contype = 'c' and pg_get_constraintdef(oid) ~ '\\mid\\M'")
    for par in [x for x in defs.split('¶') if x]:
        nome, _ = par.split('§', 1)
        sql(f'alter table public.dfp_demandas drop constraint {nome}')
    sql(f"set session_replication_role = replica; {ins}; set session_replication_role = origin")
    for par in [x for x in defs.split('¶') if x]:
        nome, d = par.split('§', 1)
        sql(f'alter table public.dfp_demandas add constraint {nome} {d} not valid')
    return f'o banco já recusa o id pela API ({erro[:90]}…): semeada como dado antigo'


XSS_LAT_ID = 'd_xss_lat_1'
XSS_LAT_RAZAO = 'Loja Coordenadas Teste Ficticia Ltda'
XSS_LAT = '-22.9<img src=x onerror="window.__xss=(window.__xss||0)+1">'
XSS_LNG = '-43.1"><img src=x onerror="window.__xss=(window.__xss||0)+1">'


def _semear_lat_maliciosa():
    """reconferência 3 (A1): o fiscal grava payload.lat/lng da ficha DELE pela RPC (concluída, para o Repositório da chefia). Se o
    banco já recusa coordenada que não é número (gatilho de formato da 2.14.1), a ficha entra como DADO ANTIGO (gravada antes da
    regra; gatilhos suspensos só nesta linha) — o app tem de mostrá-la sem executar nada"""
    p = {'id': XSS_LAT_ID, 'status': 'Concluída', 'razaoSocial': XSS_LAT_RAZAO, 'endereco': 'Rua Fictícia das Coordenadas, 10', 'bairro': 'Centro',
         'irregularidades': 'Mesas no passeio', 'lat': XSS_LAT, 'lng': XSS_LNG, 'geoInfo': 'GPS', 'coord': 'Licenciamento', 'fiscalId': 'u_fiscal2',
         'dataCriacao': HOJE, 'data': HOJE, 'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'prioridade': 'Normal',
         'validacaoStatus': 'Pendente', 'fotos': [], 'docsFiscais': []}
    r = C.rpc_como('u_fiscal2', 'dfp_salvar_demanda', {'p_demanda': p})
    if not r.get('error'):
        return 'gravada pela RPC como o fiscal'
    assert 'coordenada' in str(r.get('error')), r
    sql(f"""set session_replication_role = replica;
            insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, razao_social, validacao_status, payload, criado_por)
            values ('{XSS_LAT_ID}', 'niteroi-rj', 'u_fiscal2', 'Licenciamento', 'Concluída', '{XSS_LAT_RAZAO}', 'Pendente',
                    $j${json.dumps(p, ensure_ascii=False)}$j$::jsonb, 'u_fiscal2');
            set session_replication_role = origin""")
    return 'o banco já recusa a coordenada pela RPC: semeada como dado antigo'


def _abrir_validar_ver(page, id_, tela, erros_console, razao=XSS_LAT_RAZAO):
    """Repositório › "Validar / Ver" da ficha (openRepoModal): nada executa, a coordenada inválida aparece como «Não informado»"""
    C.ir_aba(page, 'repositorio')
    page.wait_for_function("(id) => [...document.querySelectorAll('[data-repo-view]')].some((b) => b.getAttribute('data-repo-view') === id)",
                           arg=id_, timeout=15000)
    _sem_xss(page, f'Repositório ({tela})', erros_console)
    page.evaluate("(id) => [...document.querySelectorAll('[data-repo-view]')].find((b) => b.getAttribute('data-repo-view') === id).click()", id_)
    page.wait_for_selector('#modalDetalhe:not(.hidden)', timeout=8000)
    page.wait_for_timeout(800)
    txt = page.inner_text('#modalDetalhe')
    assert razao in txt, txt[:400]
    n_img = page.evaluate("() => document.querySelectorAll('#modalBody img[onerror], #modalBody img[src=\"x\"]').length")
    assert n_img == 0, (f'A1: <img onerror> da latitude/longitude no "Validar / Ver" ({tela})', n_img, page.evaluate(XSS_JS))
    _sem_xss(page, f'"Validar / Ver" ({tela})', erros_console)
    page.click('#btnFecharModal')
    page.wait_for_selector('#modalDetalhe', state='hidden', timeout=5000)
    return txt


def _ficha_maliciosa_no_aparelho(page):
    return page.evaluate("(id) => (window.__DFP_ARMAZ__.estado().demandas || []).find((d) => d.id === id) || null", XSS_ID)


def _sem_xss(page, tela, erros_console):
    r = page.evaluate(XSS_JS)
    assert r == {'xss': 0, 'img': 0}, (f'N1: XSS armazenado pelo id da ficha em {tela}', r)
    ruins = [e for e in erros_console if 'onerror' in e or 'xss' in e.lower() or 'SyntaxError' in e or 'not a valid selector' in e]
    assert not ruins, (f'N1: erro no console em {tela}', ruins)


def xss_id_ficha(b, s):
    """reconferência N1 (ALTO): o id da ficha (dado do servidor) ia sem escape para atributos HTML (data-start-ficha, data-open-ficha,
    data-criar-retorno, data-repo-view/pdf…) — um fiscal grava pela API uma ficha com id malicioso e o script roda na tela do
    administrador. Agora nada executa em nenhuma tela (Distribuição/painel, Minhas Demandas, a ficha aberta, Repositório, fila do
    aparelho, Pós-Campo/custódia com "vínculo pendente") e o console fica sem erro"""
    como = _semear_ficha_maliciosa()
    assert sql(f"select count(*) from dfp_demandas where razao_social = '{XSS_RAZAO}'") == '1'
    como_lat = _semear_lat_maliciosa()
    assert sql(f"select left(payload->>'lat', 9) from dfp_demandas where id = '{XSS_LAT_ID}'") == '-22.9<img'
    # custódia (aval do B3): apreensão com o número de uma ficha que NÃO existe no município e lacre com uma referência estranha (o
    # mesmo tipo de texto do id malicioso) — os dois ficam sem vínculo, com a referência pendente
    r2 = C.rpc_como('u_fiscal2', 'dfp_apreensao_registrar', {'p': {'demanda_id': 'd_9999999999999', 'deposito': 'Depósito Fictício Central',
                                                                 'itens': [{'descricao': 'Mesa plástica', 'quantidade': 2}]}})
    ref_estranha = 'd_nao_sincronizada' + XSS_ID[3:40]
    r1 = C.rpc_como('u_fiscal2', 'dfp_lacre_registrar', {'p': {'numero': 'LCR-XSS-01', 'tipo': 'INTERDICAO', 'demanda_id': ref_estranha,
                                                             'endereco': 'Rua Fictícia do Teste, 1'}})
    custodia = not r2.get('error')
    pendentes = 1
    if not custodia:
        print('  (custódia indisponível neste banco:', r2.get('error'), ')')
    elif not r1.get('error'):
        pendentes = 2
    else:
        # o banco já recusa referência pendente fora do formato (correção da equipe do banco): o lacre entra com uma referência
        # válida de ficha que não existe e a referência estranha vira DADO ANTIGO (gravado antes da restrição; gatilhos suspensos só
        # nesta linha) — o painel de custódia tem de mostrá-la como texto
        print('  (o banco recusa o lacre com referência estranha:', str(r1.get('error'))[:90], '— semeada como dado antigo)')
        r1 = C.rpc_como('u_fiscal2', 'dfp_lacre_registrar', {'p': {'numero': 'LCR-XSS-01', 'tipo': 'INTERDICAO', 'demanda_id': 'd_nao_sincronizada_1',
                                                                 'endereco': 'Rua Fictícia do Teste, 1'}})
        assert not r1.get('error'), r1
        sql(f"set session_replication_role = replica; update public.dfp_lacres set demanda_ref_pendente = $r${ref_estranha}$r$ "
            f"where numero = 'LCR-XSS-01'; set session_replication_role = origin")
        assert sql("select demanda_ref_pendente from dfp_lacres where numero = 'LCR-XSS-01'") == ref_estranha
        pendentes = 2
    erros_console = []
    ctx = C.contexto(b, 1280, 860)
    page = C.pagina(ctx, s.erros)
    page.on('console', lambda m: erros_console.append(m.text) if m.type == 'error' else None)
    # 1) administrador: Distribuição (lista e painel), a ficha aberta pelo botão "Abrir Ficha", Repositório
    C.entrar(page, 'u_admin')
    C.ir_aba(page, 'distribuicao')
    if page.is_visible('#pgVerLista'):
        _sem_xss(page, 'Distribuição/painel (admin)', erros_console)
        page.click('#pgVerLista')
    page.wait_for_function("(id) => [...document.querySelectorAll('#distLista [data-open-ficha]')].some((b) => b.getAttribute('data-open-ficha') === id)",
                           arg=XSS_ID, timeout=15000)
    _sem_xss(page, 'Distribuição (admin)', erros_console)
    page.evaluate("(id) => [...document.querySelectorAll('#distLista [data-open-ficha]')].find((b) => b.getAttribute('data-open-ficha') === id).click()", XSS_ID)
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert page.input_value('#fvRazaoSocial') == XSS_RAZAO and page.input_value('#fichaDemandaId') == XSS_ID
    _sem_xss(page, 'ficha aberta (admin)', erros_console)
    C.ir_aba(page, 'repositorio')
    page.wait_for_timeout(800)
    _sem_xss(page, 'Repositório (admin)', erros_console)
    ok(f'N1: ficha com id malicioso ({como}) — Distribuição, painel, "Abrir Ficha" e Repositório do ADMINISTRADOR sem script executado nem erro')
    txt = _abrir_validar_ver(page, XSS_LAT_ID, 'admin', erros_console)
    assert 'Não informado' in txt and '-22.9' not in txt, txt[:800]
    ok(f'A1 (3ª revisão): ficha ANTIGA com latitude/longitude com marcação ({como_lat}) — o "Validar / Ver" do ADMINISTRADOR não executa '
       'nada e mostra "Não informado" (só número vira coordenada)')
    C.sair(page)
    # 2) fiscal designado: Minhas Demandas, a ficha (toque no cartão), a fila do aparelho com a ficha aguardando envio
    C.entrar(page, 'u_fiscal2', goto=False)
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_function("(id) => [...document.querySelectorAll('#minhasDemandasLista [data-start-ficha]')].some((b) => b.getAttribute('data-start-ficha') === id)",
                           arg=XSS_ID, timeout=15000)
    _sem_xss(page, 'Minhas Demandas (fiscal)', erros_console)
    page.evaluate("(id) => [...document.querySelectorAll('#minhasDemandasLista [data-cartao-ficha]')].find((c) => c.getAttribute('data-cartao-ficha') === id).querySelector('h4').click()", XSS_ID)
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert page.input_value('#fichaDemandaId') == XSS_ID
    ctx.set_offline(True)
    page.fill('#fvIrregularidades', 'Edição sem sinal da ficha com id estranho')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(800)
    assert XSS_ID in C.fila(page), C.fila(page)
    txt = _fila_modal(page)
    assert XSS_RAZAO in txt, txt[:400]
    _sem_xss(page, 'fila do aparelho (fiscal)', erros_console)
    page.click('#btnFecharSyncModal')
    ctx.set_offline(False)
    C.disparar_sync(page)
    # a RPC de gravação recusa o id fora do formato: a ficha fica na fila com o motivo (e os botões dela levam o id)
    assert C.esperar(lambda: (_ficha_maliciosa_no_aparelho(page) or {}).get('_erroSync'), 20), _ficha_maliciosa_no_aparelho(page)
    txt = _fila_modal(page)
    assert XSS_RAZAO in txt and 'identificador' in txt and 'avise a administração' in txt, txt[:600]
    _sem_xss(page, 'fila do aparelho com a recusa (fiscal)', erros_console)
    page.click('#btnFecharSyncModal')
    ok('N1: o FISCAL designado abre Minhas Demandas, a ficha e a fila do aparelho (aguardando envio e recusada pelo servidor) sem script nem erro')
    C.sair(page)
    # 3) coordenador: painel, Pós-Campo (custódia com "vínculo pendente" de referência estranha e de ficha que não existe)
    C.entrar(page, 'u_coord', goto=False)
    C.ir_aba(page, 'distribuicao')
    page.wait_for_timeout(1500)
    for b_ in page.query_selector_all('#pgFiscais [data-expandir]'):
        try:
            b_.click()
        except Exception:  # noqa: BLE001
            pass
    page.wait_for_timeout(500)
    _sem_xss(page, 'painel de gestão (coordenador)', erros_console)
    txt = _abrir_validar_ver(page, XSS_LAT_ID, 'coordenador', erros_console)
    assert 'Não informado' in txt, txt[:800]
    ok('A1 (3ª revisão): o "Validar / Ver" do COORDENADOR (mesma ficha antiga com lat/lng com marcação) também não executa nada')
    if custodia:
        C.ir_aba(page, 'pos-campo')
        page.wait_for_selector('#pcCustodia [data-vinculos-pendentes]', timeout=15000)
        pend = page.inner_text('#pcCustodia')
        assert f'{pendentes} registro(s) de custódia com vínculo pendente' in pend, pend[:600]
        assert 'd_9999999999999' in pend and 'Vínculo pendente' in pend and 'vínculo é feito sozinho' in pend, pend[:600]
        assert pendentes == 1 or '<img' in pend, ('a referência estranha aparece como TEXTO (escapada)', pend[:600])
        _sem_xss(page, 'Pós-Campo/custódia (coordenador)', erros_console)
        ok('aval B3: a chefia vê "vínculo pendente" no painel de custódia (lacre e apreensão com ficha que não é do município), com a orientação; '
           'a referência aparece como texto')
    _sem_xss(page, 'fim', erros_console)
    assert not erros_console, ('N1: o console teve erro durante as telas com a ficha de id malicioso', erros_console[:8])
    ok('N1: console sem nenhum erro em todas as telas (admin, fiscal, coordenador)')
    ctx.close()


def retorno_ficha_antiga(b, s):
    """reconferência 3 (B2): ficha ANTIGA (importada pela planilha antes da 2.14.1) com referência de várias linhas, número da ficha com
    quebra de linha e coordenada que não é número. A chefia toca em "Criar Retorno": o retorno é uma ficha NOVA — o banco recusaria
    esse texto e ele ficaria preso na fila. Agora vai com a referência numa linha só e sem a coordenada inválida, e é gravado"""
    RAZAO = 'Retorno Ficha Antiga Ficticia Ltda'
    ref = 'SEI 9900.000123/2026\nFicha Nº: *000-FORJADA*\tlinha extra'
    p = {'id': 'd_leg_ret_1', 'status': 'Concluída', 'prioridade': 'Normal', 'fiscalId': 'u_fiscal2', 'coord': 'Licenciamento', 'obsCoord': '',
         'dataCriacao': HOJE, 'data': HOJE, 'horario': '10:30', 'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'referencia': ref,
         'razaoSocial': RAZAO, 'endereco': 'Rua Fictícia do Retorno, 5', 'bairro': 'Centro', 'cnpj': '', 'irregularidades': 'Mesas no passeio',
         'relatorio': 'Relato fictício.', 'fotos': [], 'docsFiscais': [], 'validacaoStatus': 'Validada', 'numeroFicha': '1.444.444-4-0099\nX',
         'notificado': True, 'notificadoNum': 'NOT-0099/2026', 'prazoLimite': HOJE, 'lat': '-22,90', 'lng': XSS_LNG}
    # dado ANTIGO: gravado antes das regras de formato (gatilhos suspensos só nesta linha)
    sql(f"""set session_replication_role = replica;
            insert into public.dfp_demandas (id, tenant_id, numero_ficha, fiscal_id, coordenacao, status, razao_social, validacao_status, referencia_sei, payload, criado_por)
            values ('d_leg_ret_1', 'niteroi-rj', $n$1.444.444-4-0099
X$n$, 'u_fiscal2', 'Licenciamento', 'Concluída', '{RAZAO}', 'Validada', $r${ref}$r$,
                    $j${json.dumps(p, ensure_ascii=False)}$j$::jsonb, 'u_coord');
            set session_replication_role = origin""")
    assert sql("select position(chr(10) in payload->>'referencia') > 0 from dfp_demandas where id = 'd_leg_ret_1'") == 't'
    erros_console = []
    ctx = C.contexto(b, 1280, 860)
    page = C.pagina(ctx, s.erros)
    page.on('console', lambda m: erros_console.append(m.text) if m.type == 'error' else None)
    C.entrar(page, 'u_coord')
    C.ir_aba(page, 'distribuicao')
    if page.is_visible('#pgVerLista'):
        page.click('#pgVerLista')
    page.wait_for_selector('#distLista [data-criar-retorno="d_leg_ret_1"]', timeout=15000)
    page.click('#distLista [data-criar-retorno="d_leg_ret_1"]')
    novo = lambda: sql(f"select id from dfp_demandas where razao_social = '{RAZAO}' and id <> 'd_leg_ret_1'")  # noqa: E731
    assert C.esperar(novo, 20), ('B2: o retorno da ficha antiga não chegou ao servidor', C.fila(page),
                                 page.evaluate("() => (window.__DFP_ARMAZ__.estado().demandas || []).filter((d) => d._erroSync).map((d) => d._erroSync)"))
    rid = novo()
    linha = sql(f"select payload->>'referencia' || '|' || coalesce(payload->>'numeroFicha', '') || '|' || jsonb_typeof(coalesce(payload->'lat', 'null'::jsonb)) "
                f"|| '|' || jsonb_typeof(coalesce(payload->'lng', 'null'::jsonb)) || '|' || (payload->>'tipoAcao') from dfp_demandas where id = '{rid}'")
    assert linha == 'SEI 9900.000123/2026 Ficha Nº: *000-FORJADA* linha extra||null|null|Retorno', linha
    assert C.esperar(lambda: not C.fila(page), 15), C.fila(page)
    assert not page.evaluate("() => (window.__DFP_ARMAZ__.estado().demandas || []).some((d) => d._erroSync)")
    # a ficha antiga continua como estava (e editável: só valor novo é conferido)
    assert sql("select position(chr(10) in payload->>'referencia') > 0 from dfp_demandas where id = 'd_leg_ret_1'") == 't'
    assert page.evaluate(XSS_JS) == {'xss': 0, 'img': 0}
    assert not [e for e in erros_console if 'onerror' in e or 'SyntaxError' in e], erros_console
    ok('B2 (3ª revisão): "Criar Retorno" de ficha ANTIGA com referência de várias linhas, número com quebra e coordenada que não é número — '
       'o retorno é gravado no servidor com a referência numa linha só e sem coordenada; nada fica na fila')
    ctx.close()


def coordenada_virgula_ficha_antiga(b, s):
    """reconferência 4 (I9): ficha ANTIGA (planilha de antes da 2.14.1) com a coordenada em TEXTO com vírgula decimal ("-22,9035").
    A tela mostrava "Não informado" e, pior, o fiscal que abria e salvava a ficha apagava a coordenada (ia null). Agora a vírgula vale
    como o número (como no importador): a chefia vê a coordenada, o formulário a traz e a gravação a manda como NÚMERO. Texto que não é
    número (a latitude com marcação do A1) continua «Não informado»"""
    base = {'endereco': 'Rua Fictícia da Vírgula, 9', 'bairro': 'Centro', 'irregularidades': 'Mesas no passeio', 'lat': '-22,9035',
            'lng': ' -43,1234 ', 'geoInfo': 'Planilha', 'coord': 'Licenciamento', 'fiscalId': 'u_fiscal2', 'dataCriacao': HOJE, 'data': HOJE,
            'canal': 'Fisc. de Ofício', 'tipoAcao': '1ª Diligência', 'prioridade': 'Normal', 'validacaoStatus': 'Pendente', 'fotos': [], 'docsFiscais': []}
    fichas = {'d_leg_virg_campo': dict(base, id='d_leg_virg_campo', status='Em atendimento', razaoSocial='Virgula Campo Ficticia Ltda'),
              'd_leg_virg_repo': dict(base, id='d_leg_virg_repo', status='Concluída', razaoSocial='Virgula Repositorio Ficticia Ltda')}
    # dado ANTIGO: gravado antes da regra de formato do banco (gatilhos suspensos só nestas linhas)
    for fid, p in fichas.items():
        sql(f"""set session_replication_role = replica;
                insert into public.dfp_demandas (id, tenant_id, fiscal_id, coordenacao, status, razao_social, validacao_status, payload, criado_por)
                values ('{fid}', 'niteroi-rj', 'u_fiscal2', 'Licenciamento', '{p['status']}', '{p['razaoSocial']}', 'Pendente',
                        $j${json.dumps(p, ensure_ascii=False)}$j$::jsonb, 'u_fiscal2');
                set session_replication_role = origin""")
    assert sql("select string_agg(jsonb_typeof(payload->'lat'), ',') from dfp_demandas where id like 'd_leg_virg_%'") == 'string,string'
    if sql(f"select count(*) from dfp_demandas where id = '{XSS_LAT_ID}'") == '0':
        _semear_lat_maliciosa()
    erros_console = []
    ctx = C.contexto(b, 1280, 860)
    page = C.pagina(ctx, s.erros)
    page.on('console', lambda m: erros_console.append(m.text) if m.type == 'error' else None)
    # 1) coordenador: o "Validar / Ver" mostra a coordenada da ficha antiga com vírgula; a de texto com marcação continua "Não informado"
    C.entrar(page, 'u_coord')
    txt = _abrir_validar_ver(page, 'd_leg_virg_repo', 'coordenador (I9)', erros_console, razao='Virgula Repositorio Ficticia Ltda')
    assert 'Georreferenciamento: -22.9035, -43.1234' in txt, ('I9: a coordenada com vírgula decimal (dado antigo) virou "Não informado"', txt[:900])
    txt = _abrir_validar_ver(page, XSS_LAT_ID, 'coordenador (I9, texto com marcação)', erros_console)
    assert 'Não informado' in txt and '-22.9' not in txt, txt[:800]
    ok('I9 (4ª revisão): a chefia vê a coordenada da ficha antiga com vírgula decimal ("-22,9035" → -22.9035); texto que não é número '
       'continua "Não informado"')
    C.sair(page)
    # 2) fiscal: abre a ficha antiga, o formulário traz a coordenada; salvar a manda como NÚMERO (antes: ia null — a coordenada se perdia)
    C.entrar(page, 'u_fiscal2', goto=False)
    C.ir_aba(page, 'minhas-demandas')
    page.wait_for_selector('#minhasDemandasLista [data-cartao-ficha="d_leg_virg_campo"] h4', timeout=15000)
    page.click('#minhasDemandasLista [data-cartao-ficha="d_leg_virg_campo"] h4')
    page.wait_for_selector('#view-ficha:not(.hidden)', timeout=8000)
    assert page.input_value('#fichaDemandaId') == 'd_leg_virg_campo'
    assert (page.input_value('#fvLat'), page.input_value('#fvLng')) == ('-22.9035', '-43.1234'), \
        ('I9: o formulário da ficha antiga veio sem a coordenada com vírgula', page.input_value('#fvLat'), page.input_value('#fvLng'))
    page.fill('#fvIrregularidades', 'Ficha antiga com coordenada de planilha, editada')
    page.click('#btnSalvarRascunho')
    r = C.esperar(lambda: sql("select jsonb_typeof(payload->'lat') || '|' || jsonb_typeof(payload->'lng') || '|' || (payload->>'lat') || '|' || (payload->>'lng') "
                              "from dfp_demandas where id = 'd_leg_virg_campo' and payload->>'irregularidades' like 'Ficha antiga com coordenada%'"), 20)
    assert r == 'number|number|-22.9035|-43.1234', ('I9: salvar a ficha antiga tem de gravar a coordenada como número', r,
                                                     (C.ficha_local(page, 'Virgula Campo Ficticia Ltda') or {}).get('_erroSync'))
    assert C.esperar(lambda: not C.fila(page), 15), C.fila(page)
    assert not [e for e in erros_console if 'onerror' in e or 'SyntaxError' in e], erros_console
    ok('I9 (4ª revisão): o fiscal abre a ficha antiga, o formulário traz a coordenada com vírgula como número e salvar a grava como NÚMERO '
       '(-22.9035, -43.1234) — antes ia null e a coordenada se perdia')
    ctx.close()


def custodia_vinculo_pendente(b, s):
    """reconferência, aval 3.3 (B3): apreensão e lacre registrados com o número de uma ficha que ainda não existe no município ficam sem
    vínculo, com a referência pendente (banco). A chefia vê isso no painel de custódia (Pós-Campo), com a orientação; o fiscal não.
    Reconferência 3 (I6): o município tem MAIS de 5.000 registros de custódia e a pendência é a mais recente — o painel pede ao servidor
    só os pendentes (antes lia os 5.000 primeiros de todos e a pendência além deles não aparecia)"""
    r = C.rpc_como('u_fiscal2', 'dfp_apreensao_registrar', {'p': {'demanda_id': 'd_8888888888888', 'deposito': 'Depósito Fictício Norte',
                                                                'itens': [{'descricao': 'Cadeira plástica', 'quantidade': 4}]}})
    if r.get('error'):
        print('  (custódia indisponível neste banco:', r.get('error'), ') — cenário não se aplica')
        return
    assert sql("select count(*) from dfp_apreensoes where demanda_ref_pendente = 'd_8888888888888' and demanda_id is null") == '1'
    # 5.000 lacres antigos, já resolvidos, do mesmo município (semeados direto, sem gatilhos) e DEPOIS um lacre com vínculo pendente
    sql("set session_replication_role = replica; insert into public.dfp_lacres (tenant_id, numero, tipo, endereco, aplicado_por, status, aplicado_em) "
        "select 'niteroi-rj', 'LCR-VOL-' || g, 'INTERDICAO', 'Rua Fictícia do Volume, ' || g, 'u_fiscal2', 'REMOVIDO', now() - interval '400 days' + g * interval '1 minute' "
        "from generate_series(1, 5000) g; set session_replication_role = origin")
    try:
        r2 = C.rpc_como('u_fiscal2', 'dfp_lacre_registrar', {'p': {'numero': 'LCR-PEND-I6', 'tipo': 'INTERDICAO', 'demanda_id': 'd_7777777777777',
                                                                 'endereco': 'Rua Fictícia do Teste, 7'}})
        assert not r2.get('error'), r2
        assert int(sql("select count(*) from dfp_lacres where tenant_id = 'niteroi-rj'")) > 5000
        ctx = C.contexto(b, 1280, 860)
        page = C.pagina(ctx, s.erros)
        C.entrar(page, 'u_coord')
        C.ir_aba(page, 'pos-campo')
        page.wait_for_selector('#pcCustodia [data-vinculos-pendentes]', timeout=30000)
        txt = page.inner_text('#pcCustodia [data-vinculos-pendentes]')
        assert 'vínculo pendente' in txt and 'vínculo é feito sozinho' in txt and 'confira com o fiscal' in txt, txt[:700]
        lacre = page.locator('#pcCustodia [data-lacre]', has_text='LCR-PEND-I6')
        assert lacre.count() == 1 and 'd_7777777777777' in lacre.inner_text() and 'Vínculo pendente' in lacre.inner_text(), \
            ('I6: o lacre pendente mais recente (além dos 5.000 primeiros registros) não aparece como pendente', txt[:300])
        assert 'd_8888888888888' in page.inner_text('#pcCustodia')
        n_pend = int(sql("select (select count(*) from dfp_apreensoes where tenant_id = 'niteroi-rj' and (demanda_ref_pendente is not null or documento_ref_pendente is not null))"
                         " + (select count(*) from dfp_lacres where tenant_id = 'niteroi-rj' and (demanda_ref_pendente is not null or documento_ref_pendente is not null))"))
        assert f'{n_pend} registro(s) de custódia com vínculo pendente' in txt, (n_pend, txt[:300])
        ok('aval B3: a chefia vê "vínculo pendente" no painel de custódia (apreensão com ficha que ainda não existe no município), com o número '
           'citado e o que fazer')
        ok(f'I6 (3ª revisão): com mais de 5.000 registros de custódia no município, a pendência mais recente aparece (o painel pede ao servidor '
           f'só os {n_pend} pendentes)')
        ctx.close()
    finally:
        sql("set session_replication_role = replica; delete from public.dfp_lacres where numero like 'LCR-VOL-%'; set session_replication_role = origin")


def pendencia_sem_dono_outra_coordenacao(b, s):
    """reconferência N6: pendência antiga sem dono (formato anterior à 2.14.1) de um fiscal de Licenciamento — o coordenador de OUTRA
    coordenação do mesmo município não vê nem decide; o coordenador do fiscal (e a direção/administração) sim"""
    if not sql("select 1 from dfp_servidores where id = 'u_coord_pub'"):
        sql("insert into dfp_servidores (id, tenant_id, nome, matricula, coord, role, email) values "
            "('u_coord_pub', 'niteroi-rj', 'COORD PUBLICIDADE E2E', '1.555.555-5', 'Publicidade', 'coordenador', 'coordpub.e2e@fazenda.niteroi.rj.gov.br')")
        sql("insert into auth.users (email) values ('coordpub.e2e@fazenda.niteroi.rj.gov.br')")
        C.EMAIL['u_coord_pub'] = 'coordpub.e2e@fazenda.niteroi.rj.gov.br'
        C.SENHA['u_coord_pub'] = 'CoordPub2026'
        import urllib.request
        urllib.request.urlopen(urllib.request.Request(C.R.PONTE_URL + '/__senha', data=json.dumps({'email': C.EMAIL['u_coord_pub'], 'password': 'CoordPub2026'}).encode(), method='POST'))
    # último usuário do formato antigo: um fiscal que NÃO é o designado nem chefia → a ficha do u_fiscal fica sem dono identificado
    antigo = {'currentUserId': 'u_t2_fiscal', 'currentTab': 'minhas-demandas', 'coordenacoes': ['Licenciamento'],
              'users': [{'id': 'u_t2_fiscal', 'nome': 'FISCAL CIDADE TESTE', 'role': 'fiscal', 'coord': 'Geral', 'matricula': '9.222.222-2'}],
              'demandas': [_dem_antiga('d_sd_lic', 'u_fiscal', 'Sem Dono Licenciamento Ltda')]}
    ctx = C.contexto(b)
    page = C.pagina(ctx, s.erros)
    _semear_formato_antigo(page, antigo, ['d_sd_lic'])
    C.entrar(page, 'u_coord_pub', goto=False)
    page.wait_for_timeout(1500)
    txt = _fila_modal(page)
    assert 'Sem Dono Licenciamento' not in txt, ('N6: o coordenador de OUTRA coordenação viu a pendência sem dono do fiscal de Licenciamento', txt[:500])
    page.click('#btnFecharSyncModal')
    C.sair(page)
    ok('N6: pendência antiga sem dono de um fiscal de Licenciamento — o coordenador de Publicidade (mesmo município) não vê nem decide')
    C.entrar(page, 'u_coord', goto=False)
    page.wait_for_timeout(1500)
    txt = _fila_modal(page)
    assert 'Sem Dono Licenciamento' in txt and 'Assumir e enviar como minha' in txt, txt[:500]
    page.click('#btnFecharSyncModal')
    C.sair(page)
    C.entrar(page, 'u_admin', goto=False)
    page.wait_for_timeout(1500)
    txt = _fila_modal(page)
    assert 'Sem Dono Licenciamento' in txt, txt[:500]
    page.click('[data-sem-dono-acao="entregar"]')
    page.wait_for_timeout(500)
    assert 'Sem Dono Licenciamento' not in page.inner_text('#modalSyncQueue')
    page.click('#btnFecharSyncModal')
    ok('N6: o coordenador DO fiscal (Licenciamento) e a administração veem e decidem (entregue ao fiscal designado)')
    ctx.close()


def telemetria_erro_tardio(b, s):
    """reconferência N5: a resposta de ERRO de um envio do fiscal chega DEPOIS que ele saiu e outro usuário entrou na mesma página — o
    erro era registrado e enviado como do usuário que entrou (município/servidor dele). O dono é fixado na captura (o da operação):
    não sai com a sessão de quem entrou (é descartado)"""
    if sql("select count(*) from pg_proc where proname = 'dfp_registrar_erro_cliente'") == '0':
        print('  (banco sem a RPC da telemetria: cenário pulado)')
        return
    ultimo = int(sql("select coalesce(max(id), 0) from dfp_erros_cliente"))   # (os cenários anteriores também registram erros legítimos)
    ctx = C.contexto(b, 412, 915)
    page = C.pagina(ctx, s.erros)
    C.entrar(page, 'u_fiscal2')
    C.nova_ficha(page, 'Erro Tardio Ficticio Ltda', C.CNPJ_OK)
    assert C.esperar(lambda: sql("select 1 from dfp_demandas where razao_social = 'Erro Tardio Ficticio Ltda'"), 20)
    assert C.esperar(lambda: not C.fila(page), 15)
    # o próximo envio da ficha fica no ar; a resposta (recusa 22023 do servidor) só chega quando o teste liberar
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; let liberar; window.__liberar = new Promise((ok) => { liberar = ok; });
        window.__soltar = () => liberar(); window.fetch = async (u, o) => {
        if (!String(u && u.url ? u.url : u).includes('/rpc/dfp_salvar_demanda')) return f0(u, o);
        await window.__liberar;
        return new Response(JSON.stringify({ data: null, error: { code: '22023', message: 'DFP: recusa de teste do envio atrasado (erro tardio)' } }),
          { status: 200, headers: { 'Content-Type': 'application/json' } }); }; }""")
    page.fill('#fvIrregularidades', 'Edição cuja resposta vai chegar depois da troca de usuário')
    page.click('#btnSalvarRascunho')
    page.wait_for_timeout(800)
    C.sair(page, 'manter')
    C.entrar(page, 'u_coord', goto=False)
    page.evaluate("() => window.__soltar()")
    page.wait_for_timeout(1500)
    page.evaluate("() => window.__DFP_TELEMETRIA__.enviar()")
    page.wait_for_timeout(2500)
    vazou = sql("select coalesce(string_agg(tenant_id || '|' || servidor_id || '|' || codigo, '; '), '') from dfp_erros_cliente "
                f"where codigo like 'SALVAR_FICHA%' and id > {ultimo}")
    assert vazou == '', ('N5: o erro tardio do fiscal foi registrado em nome de quem entrou depois', vazou)
    assert not [x for x in page.evaluate("() => window.__DFP_TELEMETRIA__.fila()") if str(x.get('codigo', '')).startswith('SALVAR_FICHA')]
    page.evaluate("() => { window.fetch = window.__f0; }")
    ok('N5: erro de um envio do fiscal que chega depois que o coordenador entrou — dono fixado na captura (o fiscal): não vai com a '
       'sessão do coordenador (descartado)')
    ctx.close()


def _trilha_sair(uid, acao):
    return sql(f"select count(*) from dfp_auditoria where servidor_id = '{uid}' and acao = '{acao}'")


def _pendentes_trilha(page, acao):
    return page.evaluate("(a) => JSON.parse(localStorage.getItem('dfp_audit_pendente_v2') || '[]').filter((x) => x.p_acao === a).map((x) => x.owner_id)", acao)


def sair_de_todos_os_aparelhos(b, s):
    """aval 3.1 (logout local): no menu do usuário, "Sair de todos os aparelhos" (signOut de escopo GLOBAL, precisa de rede). Sem rede,
    explica que não é possível agora e nada muda; com rede, o servidor recebe a saída global e este aparelho também sai.
    Reconferência 3: (I5.2) a trilha só registra SAIR_TODOS_APARELHOS DEPOIS da confirmação do servidor — com o servidor recusando,
    registra a tentativa como SAIR_TODOS_APARELHOS_NAO_CONFIRMADO e a pessoa continua conectada; (I5.3) sem resposta em 10 s o aviso
    não diz mais "nada mudou": se a confirmação chega DEPOIS do aviso, a sessão acabou de verdade — o app avisa isso, conclui a saída
    (tela de entrada, sem chave de sessão) e não trata como «sessão encerrada em outra aba»"""
    ctx = C.contexto(b, 412, 915)
    page = ctx.new_page()   # como C.pagina, guardando o texto das janelas de aviso/confirmação
    C._PAGINAS.append(page)
    dialogos = []
    page.on('pageerror', lambda e: s.erros.append(f'pageerror: {e}'))
    page.on('dialog', lambda d: (dialogos.append(d.message), d.accept()))
    C.entrar(page, 'u_fiscal2')
    antes = len([c for c in C.chamadas() if 'logout' in c])
    ctx.set_offline(True)
    page.click('#btnMenuUsuario')
    page.wait_for_selector('#btnSairTodosAparelhos', state='visible')
    page.click('#btnSairTodosAparelhos')
    page.wait_for_timeout(800)
    assert any('Sem internet não é possível sair de todos os aparelhos agora' in d for d in dialogos), dialogos
    assert C.chaves_de_sessao(page) and not page.is_visible('#loginScreen'), 'sem rede: nada muda (continua conectado)'
    ctx.set_offline(False)
    page.evaluate("() => window.dispatchEvent(new Event('online'))")
    page.wait_for_timeout(1000)
    ok('aval 3.1: "Sair de todos os aparelhos" sem rede explica que não é possível agora e mantém a sessão')

    # I5.2 — o servidor RECUSA a saída global (erro 500 no /logout): nada de "saiu" na trilha; a tentativa fica rotulada
    assert _trilha_sair('u_fiscal2', 'SAIR_TODOS_APARELHOS') == '0'
    dialogos.clear()
    page.route('**/auth/logout', lambda r: r.fulfill(status=500, content_type='application/json', body='{"message":"falha simulada"}'))
    page.click('#btnMenuUsuario')
    page.click('#btnSairTodosAparelhos')
    assert C.esperar(lambda: any('Não foi possível sair de todos os aparelhos agora' in d for d in dialogos), 15), dialogos
    page.unroute('**/auth/logout')
    assert C.chaves_de_sessao(page) and not page.is_visible('#loginScreen'), 'servidor recusou: continua conectado'
    assert C.esperar(lambda: _trilha_sair('u_fiscal2', 'SAIR_TODOS_APARELHOS_NAO_CONFIRMADO') == '1', 10)
    assert _trilha_sair('u_fiscal2', 'SAIR_TODOS_APARELHOS') == '0' and not _pendentes_trilha(page, 'SAIR_TODOS_APARELHOS'), \
        'I5.2: a trilha registrou uma saída de todos os aparelhos que o servidor não confirmou'
    assert 'não confirmou' in sql("select detalhes->>'motivo' from dfp_auditoria where servidor_id = 'u_fiscal2' and acao = 'SAIR_TODOS_APARELHOS_NAO_CONFIRMADO'")
    ok('I5.2 (3ª revisão): servidor recusa a saída global — a pessoa continua conectada e a trilha registra só a TENTATIVA '
       '(SAIR_TODOS_APARELHOS_NAO_CONFIRMADO), nunca uma saída que não houve')

    # I5.3 — o /logout responde DEPOIS dos 10 s (12,5 s): o aviso não diz "nada mudou"; quando a confirmação chega, o app avisa que a
    # sessão acabou e conclui a saída (sem o aviso de "sessão encerrada em outra aba" nem recarga)
    dialogos.clear()
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (String(u && u.url ? u.url : u).includes('/auth/logout')) await new Promise((r) => setTimeout(r, 12500));
        return f0(u, o); }; window.__marca_sem_recarga = 1; }""")
    page.click('#btnMenuUsuario')
    page.click('#btnSairTodosAparelhos')
    assert C.esperar(lambda: any('ainda não confirmou a saída de todos os aparelhos' in d for d in dialogos), 14), dialogos
    aviso = [d for d in dialogos if 'ainda não confirmou' in d][0]
    assert 'Nada mudou' not in aviso and 'você será avisado' in aviso, aviso
    assert _trilha_sair('u_fiscal2', 'SAIR_TODOS_APARELHOS') == '0'
    assert C.esperar(lambda: any('O servidor confirmou agora a saída de todos os aparelhos' in d for d in dialogos), 15), dialogos
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=10000)
    assert not C.chaves_de_sessao(page), C.chaves_de_sessao(page)
    assert page.evaluate("() => window.__marca_sem_recarga") == 1, 'a confirmação tardia recarregou a página (tratada como troca de sessão)'
    assert page.evaluate("() => sessionStorage.getItem('dfp_aviso_troca_sessao_v1')") is None
    assert _pendentes_trilha(page, 'SAIR_TODOS_APARELHOS') == ['u_fiscal2'], _pendentes_trilha(page, 'SAIR_TODOS_APARELHOS')
    saidas = [c for c in C.chamadas() if 'logout' in c][antes:]
    assert any(c.get('scope') == 'global' and c.get('logout') == 'teste.' + C.auth_uid('u_fiscal2') for c in saidas), saidas
    page.evaluate("() => { window.fetch = window.__f0; }")
    ok('I5.3 (3ª revisão): sem resposta em 10 s, o aviso diz que a sessão pode ser encerrada se a confirmação chegar (não "nada mudou"); '
       'a confirmação tardia encerra a sessão COM aviso próprio e a saída é concluída (sem chave de sessão, sem "outra aba", sem recarga)')

    # caminho normal: a saída global vai ao servidor; a trilha registra SAIR_TODOS_APARELHOS depois da confirmação (sobe com a sessão
    # do próprio fiscal na próxima entrada — a dele já tinha acabado)
    C.entrar(page, 'u_fiscal2', goto=False)
    assert C.esperar(lambda: _trilha_sair('u_fiscal2', 'SAIR_TODOS_APARELHOS') == '1', 20), 'a saída confirmada depois do aviso subiu na entrada seguinte'
    assert sql("select detalhes->>'confirmacao_tardia' || '|' || (detalhes->>'registrado_offline') from dfp_auditoria "
               "where servidor_id = 'u_fiscal2' and acao = 'SAIR_TODOS_APARELHOS'") == 'true|true'
    dialogos.clear()
    antes = len([c for c in C.chamadas() if 'logout' in c])
    page.click('#btnMenuUsuario')
    page.click('#btnSairTodosAparelhos')
    page.wait_for_selector('#loginScreen:not(.hidden)', timeout=15000)
    assert any('Sair de todos os aparelhos?' in d for d in dialogos), dialogos
    saidas = [c for c in C.chamadas() if 'logout' in c][antes:]
    assert any(c.get('scope') == 'global' and c.get('logout') == 'teste.' + C.auth_uid('u_fiscal2') for c in saidas), saidas
    assert not C.chaves_de_sessao(page), C.chaves_de_sessao(page)
    assert _pendentes_trilha(page, 'SAIR_TODOS_APARELHOS') == ['u_fiscal2']
    ok('aval 3.1: com rede, a saída GLOBAL vai ao servidor com o token do fiscal (todas as sessões) e este aparelho volta à tela de entrada; '
       'a trilha registra a saída só depois da confirmação')

    # I14 (4ª revisão) — saída global sem resposta em 10 s; logo depois, a pessoa sai do jeito NORMAL ("Encerrar sessão") e OUTRA entra
    # no mesmo aparelho. Quando a confirmação tardia chega, a biblioteca apaga a sessão guardada (a de quem entrou depois) e emite
    # SIGNED_OUT: esse SIGNED_OUT não pode ser ignorado — antes, o pedido global seguia "no ar" depois da saída normal e a tela do
    # coordenador ficava aberta SEM sessão (nem tela de entrada, nem aviso). A resposta do /logout global só sai quando o teste libera.
    C.entrar(page, 'u_fiscal2', goto=False)
    dialogos.clear()
    page.evaluate("""() => { const f0 = window.fetch.bind(window); window.__f0 = f0; window.fetch = async (u, o) => {
        if (String(u && u.url ? u.url : u).includes('/auth/logout') && String((o && o.body) || '').includes('"scope":"global"'))
          await new Promise((r) => { window.__liberar_logout_global = r; });
        return f0(u, o); }; }""")
    page.click('#btnMenuUsuario')
    page.click('#btnSairTodosAparelhos')
    assert C.esperar(lambda: any('ainda não confirmou a saída de todos os aparelhos' in d for d in dialogos), 14), dialogos
    C.sair(page)   # saída normal, com o pedido global ainda no ar
    C.entrar(page, 'u_coord', goto=False)
    assert C.chaves_de_sessao(page) and page.evaluate("() => typeof window.__liberar_logout_global") == 'function'
    page.evaluate("() => window.__liberar_logout_global()")   # a confirmação da saída global chega agora (tarde)
    try:
        page.wait_for_selector('#loginScreen:not(.hidden)', timeout=10000)
        voltou_a_entrada = True
    except Exception:
        voltou_a_entrada = False
    assert voltou_a_entrada, ('I14: a confirmação tardia apagou a sessão de quem entrou depois (u_coord), mas o SIGNED_OUT foi IGNORADO '
                              f'— a tela seguiu aberta sem sessão (chaves: {C.chaves_de_sessao(page)})')
    page.wait_for_timeout(800)
    assert not C.chaves_de_sessao(page), C.chaves_de_sessao(page)
    assert not any('O servidor confirmou agora' in d for d in dialogos), dialogos
    ok('I14 (4ª revisão): saída normal logo depois de uma saída global ainda sem resposta — o pedido global deixa de valer; quando a '
       'confirmação tardia apaga a sessão de quem entrou depois, o SIGNED_OUT é tratado (volta à tela de entrada, sem chave de sessão, '
       'sem o aviso de "confirmou agora" dirigido a outra pessoa)')
    ctx.close()


def main():
    global HOJE
    C.preparar_banco()
    HOJE = sql("select to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')")
    procs = C.subir()
    s = C.Suite('CORREÇÕES URGENTES — perda e vazamento no aparelho (QA-1, CONF-1, CONF-3, ERR-2, telemetria, M1/M2/M3/M7/M8)')
    so = [x for x in os.environ.get('DFP_CU_CENARIOS', '').split(',') if x]
    # o servidor limita a 6 reservas de talão por tipo e servidor a cada 24 h, e cada contexto novo reserva o talão ao entrar: os
    # cenários que só entram com u_fiscal (sem emitir) ficam DEPOIS de fila_no_celular, que emite sem sinal com o talão do aparelho
    cenarios = [qa1, vazamento_outro_municipio, vazamento_mesmo_municipio, vazamento_documento, migracao_formato_antigo,
                fila_no_celular, validada_somente_leitura, importacao_planilha_setor, telemetria, telemetria_dono, sair_sem_sinal,
                migracao_pendencia_da_chefia, sessao_outra_aba, sessao_trocada_no_meio_do_envio, coordenacao_renomeada, coordenador_outra_coordenacao, xss_id_ficha,
                retorno_ficha_antiga, coordenada_virgula_ficha_antiga, custodia_vinculo_pendente, pendencia_sem_dono_outra_coordenacao, telemetria_erro_tardio, sair_de_todos_os_aparelhos, teto_carga]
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
