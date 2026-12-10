#!/usr/bin/env python3
"""Mutações pontuais no app (CÓPIA em qa/repo) em fluxos centrais sem teste conhecido; para cada uma, roda só as suítes
de tela relevantes e registra se alguma acusou (exit != 0). Um processo pesado por vez (sequencial).
Uso: python3 -I mutacoes.py [M1 M2 ...]"""
import json
import os
import shutil
import subprocess
import sys
import time

F = '/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/fase0/auditoria-retaguarda'
APP = f'{F}/qa/repo/app/index.html'
ORIG = f'{F}/qa/index.original.html'

MUT = {
    'M1': ('sincronização: resposta "conflito" do servidor tratada como gravação bem-sucedida (edição perdida em silêncio)',
           "if (data && data.status === 'conflito') {", "if (data && data.status === 'conflito_MUTANTE') {",
           ['run_novidades', 'run_e2e', 'run_consulta_campo']),
    'M2': ('carga das demandas: teto de 5.000 cai para 500 (lista da chefia truncada em silêncio)',
           'for (let from = 0; from < 5000; from += page) {', 'for (let from = 0; from < 500; from += page) {',
           ['run_e2e', 'run_fase4', 'run_novidades']),
    'M3': ('logout: fichas ainda NÃO sincronizadas são apagadas do aparelho (perda de trabalho de campo)',
           'state.demandas = state.demandas.filter((d) => pendIds.has(d.id));', 'state.demandas = [];',
           ['run_e2e', 'run_menu_usuario', 'run_novidades']),
    'M4': ('emissão: o QR do portal do contribuinte nunca é ativado (token errado; falha engolida)',
           "await sbClient.rpc('dfp_portal_ativar', { p_documento_id: doc.id, p_token: tokenPortal });",
           "await sbClient.rpc('dfp_portal_ativar', { p_documento_id: doc.id, p_token: tokenPortal + 'x' });",
           ['run_fase5', 'run_fase3', 'run_e2e']),
    'M5': ('férias: o botão "Indeferir" APROVA o pedido',
           "const aprovar = b.dataset.decidir === '1';", "const aprovar = b.dataset.decidir !== 'nunca';",
           ['run_fase6']),
    'M6': ('entrega por AR: a data do recebimento gravada é sempre a de hoje (prazo contado da data errada)',
           "p_evento: 'RECEBIDO', p: { data_ar: v('pcEntDataAr')", "p_evento: 'RECEBIDO', p: { data_ar: new Date().toISOString().slice(0, 10)",
           ['run_entrega_ciencia']),
    'M7': ('sincronização: ficha que falha ao gravar (erro do servidor) sai da fila de reenvio (perda de dado)',
           "            addOfflineQueueId(d.id);\n            return { status: 'erro', erro: msg };",
           "            removeOfflineQueueId(d.id);\n            return { status: 'erro', erro: msg };",
           ['run_novidades', 'run_e2e', 'run_consulta_campo']),
    'M8': ('validação da chefia: "Solicitar ajuste" (devolução) grava a ficha como VALIDADA',
           "d.validacaoStatus = 'Não Validada';\n            d.validacaoParecer = document.getElementById('modalChefiaParecer').value.trim();",
           "d.validacaoStatus = 'Validada';\n            d.validacaoParecer = document.getElementById('modalChefiaParecer').value.trim();",
           ['run_e2e', 'run_fase4']),
}


def main():
    alvo = sys.argv[1:] or list(MUT)
    if not os.path.exists(ORIG):
        shutil.copy(APP, ORIG)
    base = open(ORIG, encoding='utf-8').read()
    res = {}
    for k in alvo:
        desc, de, para, suites = MUT[k]
        n = base.count(de)
        if n != 1:
            res[k] = {'erro': f'trecho encontrado {n} vezes'}
            print(k, 'ERRO: trecho encontrado', n, 'vezes', flush=True)
            continue
        open(APP, 'w', encoding='utf-8').write(base.replace(de, para, 1))
        ini = time.time()
        p = subprocess.run(['bash', f'{F}/qa/rodar_e2e_copia.sh', f'mut_{k}', *suites], capture_output=True, text=True)
        linhas = [l for l in p.stdout.splitlines() if l.strip()]
        acusou = [l.split(':')[0] for l in linhas if 'exit=0' not in l]
        res[k] = {'descricao': desc, 'suites': suites, 'acusada_por': acusou, 'sobreviveu': not acusou,
                  'tempo_s': round(time.time() - ini), 'saida': linhas}
        print(k, 'SOBREVIVEU' if not acusou else f'MORTA por {acusou}', f'({round(time.time() - ini)} s)', flush=True)
        open(APP, 'w', encoding='utf-8').write(base)   # restaura sempre
    anterior = {}
    if os.path.exists(f'{F}/qa/mutacoes_resultado.json'):
        anterior = json.load(open(f'{F}/qa/mutacoes_resultado.json'))
    anterior.update(res)
    json.dump(anterior, open(f'{F}/qa/mutacoes_resultado.json', 'w'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
