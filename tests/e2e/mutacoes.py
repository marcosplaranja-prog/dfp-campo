#!/usr/bin/env python3
"""QA-2 (auditoria da retaguarda, Fase 0) adaptado à 2.14.1 e ampliado na 2.14.2: doze mutações pontuais em fluxos centrais do app
(M9–M12: assinatura do relatório — toque duplo, ficha travada, fila sem laço, rascunho marcado). Para cada uma, aplica a
mutação numa CÓPIA de app/ (o repositório não é tocado), roda só as suítes de tela que devem acusá-la e registra se alguma acusou
(saída ≠ 0). Uma mutação "sobrevive" se todas as suítes passarem com ela — sinal de buraco na rede de proteção.
Na Fase 0, 7 das 8 sobreviveram; os testes novos (run_correcoes_urgentes, run_fase6 e run_entrega_ciencia) existem para matá-las.
Uso: PGHOST=… python3 tests/e2e/mutacoes.py [M1 M2 …]      (sem argumento = as 12; um processo por vez)
Banco e portas: DFP_E2E_DB (padrão dfp_f05_app_mut) e DFP_E2E_PORTA_* (padrão 8861/8862/8863/8864/8865) — não colide com a rodada normal.
Controle: antes das mutações, os mesmos cenários rodam com o app SEM mutação e têm de passar (senão uma "morte" não provaria nada);
DFP_MUT_SEM_CONTROLE=1 pula o controle.
Saída: uma linha por mutação e o resumo "N/12 mortas"; JSON em build/ci-logs/mutacoes.json; logs em build/ci-logs/mut_<M>_<suíte>.log."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

E2E = os.path.dirname(os.path.abspath(__file__))
RAIZ = os.path.dirname(os.path.dirname(E2E))
LOGS = os.environ.get('DFP_CI_LOGS', os.path.join(RAIZ, 'build', 'ci-logs'))

# id: (descrição, trecho original, trecho mutante, [(suíte, cenários da suíte ou '')])
MUT = {
    'M1': ('sincronização: resposta "conflito" do servidor tratada como gravação bem-sucedida (edição perdida em silêncio)',
           "if (data && data.status === 'conflito') {", "if (data && data.status === 'conflito_MUTANTE') {",
           [('run_correcoes_urgentes', 'fila_no_celular')]),
    'M2': ('carga das demandas: teto de 5.000 cai para 500 (lista da chefia truncada em silêncio)',
           'for (let from = 0; from < 5000; from += page) {', 'for (let from = 0; from < 500; from += page) {',
           [('run_correcoes_urgentes', 'teto_carga')]),
    'M3': ('logout: fichas ainda NÃO sincronizadas são apagadas do aparelho (perda de trabalho de campo)',
           'state.demandas = state.demandas.filter((d) => pendIds.has(d.id));', 'state.demandas = [];',
           [('run_correcoes_urgentes', 'vazamento_outro_municipio')]),
    'M4': ('emissão: o QR do portal do contribuinte nunca é ativado (token errado; falha engolida)',
           "await sbClient.rpc('dfp_portal_ativar', { p_documento_id: doc.id, p_token: tokenPortal });",
           "await sbClient.rpc('dfp_portal_ativar', { p_documento_id: doc.id, p_token: tokenPortal + 'x' });",
           [('run_fase3', '')]),
    'M5': ('férias: o botão "Indeferir" APROVA o pedido',
           "const aprovar = b.dataset.decidir === '1';", "const aprovar = b.dataset.decidir !== 'nunca';",
           [('run_fase6', '')]),
    'M6': ('entrega por AR: a data do recebimento gravada é sempre a de hoje (prazo contado da data errada)',
           "p_evento: 'RECEBIDO', p: { data_ar: v('pcEntDataAr')", "p_evento: 'RECEBIDO', p: { data_ar: new Date().toISOString().slice(0, 10)",
           [('run_entrega_ciencia', '')]),
    'M7': ('sincronização: ficha que falha ao gravar (erro do servidor) sai da fila de reenvio (perda de dado)',
           "            addOfflineQueueId(d.id);\n            return { status: 'erro', erro: msg };",
           "            removeOfflineQueueId(d.id);\n            return { status: 'erro', erro: msg };",
           [('run_correcoes_urgentes', 'qa1')]),
    'M8': ('validação da chefia: "Solicitar ajuste" (devolução) grava a ficha como VALIDADA',
           "d.validacaoStatus = 'Não Validada';\n            d.validacaoParecer = document.getElementById('modalChefiaParecer').value.trim();",
           "d.validacaoStatus = 'Validada';\n            d.validacaoParecer = document.getElementById('modalChefiaParecer').value.trim();",
           [('run_correcoes_urgentes', 'validada_somente_leitura')]),
    # v2.14.2 (Fase 0.6): assinatura do relatório
    'M9': ('assinatura: sem a trava do toque duplo, dois envios da tela de assinatura (duas chamadas ao servidor)',
           'if (!c || c.assinando) return;   // toque duplo', 'if (!c) return;   // toque duplo',
           [('run_assinatura_relatorio', 'fluxo_completo')]),
    'M10': ('ficha assinada: o app deixa editar (sem o "só leitura" da ficha travada; o servidor recusa depois)',
            "return !!d && !d.isTest && ((me.role === 'fiscal' && d.validacaoStatus === 'Validada') || fichaTravada(d));",
            "return !!d && !d.isTest && ((me.role === 'fiscal' && d.validacaoStatus === 'Validada'));",
            [('run_assinatura_relatorio', 'fluxo_completo')]),
    'M11': ('fila: a recusa definitiva DFP_FICHA_ASSINADA volta a ser reenviada a cada sincronização (laço)',
            '          if (d._erroSync) continue;', "          if (d._erroSync && d._erroSyncCodigo !== 'DFP_FICHA_ASSINADA') continue;",
            [('run_assinatura_relatorio', 'fila_sem_laco')]),
    'M12': ('rascunho sem sinal: o PDF NÃO assinado sai sem a faixa e a marca-d\'água "NÃO ASSINADO — rascunho"',
            'if (opcoes.rascunho) marcarNaoAssinado(doc);', 'if (opcoes.rascunho && false) marcarNaoAssinado(doc);',
            [('run_assinatura_relatorio', 'sem_rede')]),
}


def main():
    alvo = sys.argv[1:] or list(MUT)
    os.makedirs(LOGS, exist_ok=True)
    original = open(os.path.join(RAIZ, 'app', 'index.html'), encoding='utf-8').read()
    env = dict(os.environ)
    env.setdefault('DFP_E2E_DB', 'dfp_f05_app_mut')
    for var, porta in (('DFP_E2E_PORTA_APP', '8861'), ('DFP_E2E_PORTA_PONTE', '8862'), ('DFP_E2E_PORTA_SW_IMPORTACAO', '8863'),
                       ('DFP_E2E_PORTA_SW_FALHA', '8864'), ('DFP_E2E_PORTA_TERCEIRO', '8865')):
        env.setdefault(var, porta)
    res = {}

    def rodar(rotulo, pasta, suite, cen):
        e = dict(env, DFP_E2E_APP=pasta, DFP_CU_CENARIOS=cen)
        log = os.path.join(LOGS, f'mut_{rotulo}_{suite}{"_" + cen if cen else ""}.log')
        with open(log, 'w', encoding='utf-8') as f:
            return subprocess.run([sys.executable, os.path.join(E2E, suite + '.py')], env=e, stdout=f, stderr=subprocess.STDOUT, timeout=1200).returncode

    if os.environ.get('DFP_MUT_SEM_CONTROLE') != '1':
        alvos = sorted({par for k in alvo for par in MUT[k][3]})
        ruins = [f'{s_}{":" + c_ if c_ else ""}' for s_, c_ in alvos if rodar('M0', os.path.join(RAIZ, 'app'), s_, c_) != 0]
        print(f"M0 (controle, app sem mutação): {'ok — ' + str(len(alvos)) + ' cenário(s) passam' if not ruins else 'FALHOU em ' + ', '.join(ruins)}", flush=True)
        res['M0'] = {'descricao': 'controle: os cenários usados, com o app sem mutação', 'cenarios': [f'{s_}:{c_}' for s_, c_ in alvos], 'falharam': ruins}
        if ruins:
            json.dump(res, open(os.path.join(LOGS, 'mutacoes.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
            sys.exit(2)
    for k in alvo:
        desc, de, para, suites = MUT[k]
        n = original.count(de)
        if n != 1:
            res[k] = {'descricao': desc, 'erro': f'trecho encontrado {n} vezes'}
            print(f'{k}: ERRO — trecho encontrado {n} vezes', flush=True)
            continue
        copia = tempfile.mkdtemp(prefix=f'dfp-mut-{k}-')
        try:
            shutil.copytree(os.path.join(RAIZ, 'app'), copia, dirs_exist_ok=True)
            open(os.path.join(copia, 'index.html'), 'w', encoding='utf-8').write(original.replace(de, para, 1))
            ini, acusou, saidas = time.time(), [], []
            for suite, cen in suites:
                rc = rodar(k, copia, suite, cen)
                saidas.append(f'{suite}{":" + cen if cen else ""} exit={rc}')
                if rc != 0:
                    acusou.append(suite + (f':{cen}' if cen else ''))
            res[k] = {'descricao': desc, 'suites': [s for s, _ in suites], 'acusada_por': acusou, 'sobreviveu': not acusou,
                      'tempo_s': round(time.time() - ini), 'saidas': saidas}
            print(f"{k}: {'SOBREVIVEU' if not acusou else 'MORTA por ' + ', '.join(acusou)} ({round(time.time() - ini)} s) — {desc}", flush=True)
        finally:
            shutil.rmtree(copia, ignore_errors=True)
    subprocess.run(['psql', '-h', os.environ.get('PGHOST', '/tmp'), '-p', os.environ.get('PGPORT', '5433'), '-U', os.environ.get('PGUSER', 'postgres'),
                    '-X', '-q', '-d', 'postgres', '-c', f"drop database if exists {env['DFP_E2E_DB']}"], capture_output=True)
    json.dump(res, open(os.path.join(LOGS, 'mutacoes.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    muts = {k: v for k, v in res.items() if k != 'M0'}
    mortas = sum(1 for v in muts.values() if v.get('acusada_por'))
    print(f'\n== MUTAÇÕES: {mortas}/{len(muts)} mortas', flush=True)
    sys.exit(0 if mortas == len(muts) and len(muts) == len(alvo) else 1)


if __name__ == '__main__':
    main()
