#!/usr/bin/env python3
"""Contagens de manutenibilidade que ameaçam a confiabilidade (index.html, integracoes.js, importador.js).
Heurísticas por texto (sem parser completo): cada contagem lista exemplos com arquivo:linha para conferência manual.
Uso: python3 -I manutenibilidade.py <raiz_app> <saida.json>"""
import json
import re
import sys
from collections import Counter, defaultdict

RAIZ = sys.argv[1]
OUT = sys.argv[2]
ARQS = ['index.html', 'integracoes.js', 'importador.js']
res = {}


def linhas(arq):
    return open(f'{RAIZ}/{arq}', encoding='utf-8').read().split('\n')


def js_de(arq):
    """Linhas de JS (no index.html, só dentro de <script> inline)."""
    ls = linhas(arq)
    if not arq.endswith('.html'):
        return [(i + 1, l) for i, l in enumerate(ls)]
    out, dentro = [], False
    for i, l in enumerate(ls):
        if re.search(r'<script(?![^>]*\bsrc=)[^>]*>', l):
            dentro = True
            continue
        if '</script>' in l:
            dentro = False
            continue
        if dentro:
            out.append((i + 1, l))
    return out


# 1) chamadas rpc() e tratamento do erro
rpc = {'total': 0, 'sem_error_desestruturado': [], 'error_ignorado': [], 'com_tratamento': 0}
for arq in ARQS:
    ls = linhas(arq)
    for i, l in enumerate(ls):
        if not re.search(r'(sbClient\.rpc|\brpc)\(\s*[\'"]', l) or 'function rpc' in l:
            continue
        rpc['total'] += 1
        janela = ' '.join(ls[max(0, i - 2):i + 1])
        m = re.search(r'\{\s*([^}]*)\}\s*=\s*await\s+(?:sbClient\.rpc|rpc)\(', janela)
        if not m or 'error' not in m.group(1):
            # sem desestruturar o erro: pode ser Promise.all / .then / await solto
            rpc['sem_error_desestruturado'].append(f'{arq}:{i + 1}: {l.strip()[:110]}')
            continue
        nome = 'error'
        mm = re.search(r'error\s*:\s*([A-Za-z_$][\w$]*)', m.group(1))
        if mm:
            nome = mm.group(1)
        depois = '\n'.join(ls[i + 1:i + 10])
        if re.search(r'\b' + re.escape(nome) + r'\b', depois) or re.search(r'\b' + re.escape(nome) + r'\b', l.split('rpc(', 1)[1]):
            rpc['com_tratamento'] += 1
        else:
            rpc['error_ignorado'].append(f'{arq}:{i + 1}: {l.strip()[:110]}')
res['rpc'] = {'total': rpc['total'], 'com_tratamento_do_error': rpc['com_tratamento'],
              'sem_desestruturar_error_n': len(rpc['sem_error_desestruturado']), 'sem_desestruturar_error': rpc['sem_error_desestruturado'],
              'error_desestruturado_mas_ignorado_n': len(rpc['error_ignorado']), 'error_desestruturado_mas_ignorado': rpc['error_ignorado']}

# 2) innerHTML/insertAdjacentHTML/outerHTML com interpolação ${...} sem escape
ESC = re.compile(r'^\s*(esc|escapeHtml|escHtml|chip|h4|vazio|brl|dataBR|dataHora|icone|icon|Number|String\(Number|fmt|formatar|n\(|\d)')
inner = {'atribuicoes_html': 0, 'com_interpolacao': 0, 'interpolacoes': 0, 'interpolacoes_sem_escape': 0, 'exemplos': []}
for arq in ARQS:
    src = '\n'.join(linhas(arq))
    for m in re.finditer(r'(innerHTML|outerHTML)\s*[+]?=\s*|insertAdjacentHTML\([^,]+,\s*', src):
        inner['atribuicoes_html'] += 1
        trecho = src[m.end():m.end() + 4000]
        if not trecho.startswith('`'):
            continue
        # fecha o template literal (ignora aninhamento profundo)
        fim, prof, k = None, 0, 1
        while k < len(trecho):
            c = trecho[k]
            if c == '\\':
                k += 2
                continue
            if trecho.startswith('${', k):
                prof += 1
                k += 2
                continue
            if c == '}' and prof:
                prof -= 1
            elif c == '`' and not prof:
                fim = k
                break
            k += 1
        corpo = trecho[1:fim] if fim else trecho[1:2000]
        exprs = re.findall(r'\$\{([^{}]*(?:\{[^{}]*\}[^{}]*)*)\}', corpo)
        if exprs:
            inner['com_interpolacao'] += 1
        for e in exprs:
            inner['interpolacoes'] += 1
            if not ESC.match(e) and not re.search(r'\b(esc|escapeHtml)\(', e) and not re.fullmatch(r'\s*[\w.$]+\s*\?\s*[\'"`][^\'"`]*[\'"`]\s*:\s*[\'"`][^\'"`]*[\'"`]\s*', e):
                inner['interpolacoes_sem_escape'] += 1
                if len(inner['exemplos']) < 40:
                    ln = src[:m.start()].count('\n') + 1
                    inner['exemplos'].append(f'{arq}:{ln}: ${{{e.strip()[:80]}}}')
res['innerHTML'] = inner

# 3) catch vazios
cat = {'n': 0, 'exemplos': []}
for arq in ARQS:
    for i, l in js_de(arq) if arq.endswith('.html') else [(i + 1, l) for i, l in enumerate(linhas(arq))]:
        for m in re.finditer(r'catch\s*(\([^)]*\))?\s*\{\s*\}|\.catch\(\s*\(\s*\w*\s*\)\s*=>\s*\{\s*\}\s*\)|\.catch\(\s*\(\)\s*=>\s*(null|undefined|\{\})\s*\)', l):
            cat['n'] += 1
            if len(cat['exemplos']) < 15:
                cat['exemplos'].append(f'{arq}:{i}: {l.strip()[:100]}')
res['catch_vazio'] = cat

# 4) funções gigantes (contagem de chaves a partir da declaração)
func = []
for arq in ARQS:
    js = js_de(arq)
    textos = [l for _, l in js]
    nums = [n for n, _ in js]
    for idx, l in enumerate(textos):
        m = re.search(r'(?:async\s+)?function\s+([A-Za-z_$][\w$]*)\s*\(|(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?\([^)]*\)\s*=>\s*\{|^\s{2,}(?:async\s+)?([A-Za-z_$][\w$]*)\s*\([^)]*\)\s*\{\s*$', l)
        if not m:
            continue
        nome = m.group(1) or m.group(2) or m.group(3)
        if nome in ('if', 'for', 'while', 'switch', 'catch', 'function'):
            continue
        prof, iniciou = 0, False
        for j in range(idx, min(len(textos), idx + 6000)):
            s = re.sub(r"'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"", '', textos[j])
            for c in s:
                if c == '{':
                    prof += 1
                    iniciou = True
                elif c == '}':
                    prof -= 1
            if iniciou and prof <= 0:
                func.append((j - idx + 1, f'{arq}:{nums[idx]}', nome))
                break
func.sort(reverse=True)
res['funcoes'] = {'analisadas': len(func), 'acima_100_linhas': sum(1 for f in func if f[0] > 100),
                  'acima_300_linhas': sum(1 for f in func if f[0] > 300), 'top15': [f'{n} linhas — {loc} {nome}' for n, loc, nome in func[:15]]}

# 5) duplicação: janelas de 6 linhas normalizadas (>= 40 caracteres) repetidas
jan = defaultdict(list)
for arq in ARQS:
    js = js_de(arq)
    norm = [(n, re.sub(r'\s+', ' ', l.strip())) for n, l in js]
    norm = [(n, l) for n, l in norm if len(l) > 3 and not l.startswith('//')]
    for k in range(len(norm) - 6):
        bloco = '\n'.join(l for _, l in norm[k:k + 6])
        if len(bloco) >= 240:
            jan[bloco].append(f'{arq}:{norm[k][0]}')
dups = {b: v for b, v in jan.items() if len(v) > 1}
res['duplicacao'] = {'blocos_6_linhas_repetidos': len(dups),
                     'exemplos': [f'{len(v)}x: ' + ', '.join(v[:4]) + ' | ' + b.split(chr(10))[0][:80] for b, v in sorted(dups.items(), key=lambda x: -len(x[1]))[:10]]}

# 6) estado global: declarações no nível 0 dos <script> do index.html e atribuições a window.*
glob = {'decl_nivel_superior': 0, 'window_atrib': 0, 'localStorage_chaves': 0}
js = js_de('index.html')
prof = 0
for n, l in js:
    s = re.sub(r"'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"|`[^`]*`", '', l)
    if prof <= 1 and re.match(r'\s*(let|var|const)\s+[A-Za-z_$]', l):
        glob['decl_nivel_superior'] += 1
    prof += s.count('{') - s.count('}')
src = '\n'.join(linhas('index.html'))
glob['window_atrib'] = len(re.findall(r'\bwindow\.[A-Za-z_$][\w$]*\s*=[^=]', src))
glob['localStorage_chaves'] = len(set(re.findall(r'localStorage\.(?:get|set|remove)Item\(\s*([A-Za-z_$][\w$.]*|[\'"][^\'"]+[\'"])', src)))
res['estado_global'] = glob
res['tamanho'] = {a: len(linhas(a)) for a in ARQS}
json.dump(res, open(OUT, 'w'), ensure_ascii=False, indent=1)
print(json.dumps({k: (v if k in ('tamanho', 'estado_global') else {kk: vv for kk, vv in v.items() if not isinstance(vv, list)}) for k, v in res.items()}, ensure_ascii=False, indent=1))
