#!/usr/bin/env python3
"""Portas TCP que uma suíte de tela abre, já com as variáveis de ambiente aplicadas (DFP_E2E_PORTA_*; padrões = os de sempre).
Usado por scripts/ci-local.sh para conferir, antes de cada suíte, se outra rodada da máquina já ocupa alguma delas.
Uso: python3 tests/e2e/portas_e2e.py run_x   → "8765 8766 …" """
import os
import re
import sys

E2E = os.path.dirname(os.path.abspath(__file__))


def portas(suite):
    arq = os.path.join(E2E, suite if suite.endswith('.py') else suite + '.py')
    txt = open(arq, encoding='utf-8').read()
    achadas = []
    for var, padrao in re.findall(r"os\.environ\.get\('(DFP_E2E_PORTA_[A-Z_]+)',\s*'(\d+)'\)", txt):
        achadas.append(int(os.environ.get(var) or padrao))
    # toda suíte que usa o arnês comum (run_e2e / correcoes_comum) abre o app e a ponte
    if suite.startswith('run_e2e') or re.search(r'^import (run_e2e|correcoes_comum)', txt, re.M):
        achadas += [int(os.environ.get('DFP_E2E_PORTA_APP') or 8765), int(os.environ.get('DFP_E2E_PORTA_PONTE') or 8766)]
    return sorted(set(achadas))


if __name__ == '__main__':
    print(' '.join(str(p) for p in portas(sys.argv[1])))
