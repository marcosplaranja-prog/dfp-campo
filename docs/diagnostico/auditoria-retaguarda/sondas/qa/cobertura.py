#!/usr/bin/env python3
"""Mapa de cobertura: RPCs que o app chama (index.html, integracoes.js, importador.js) x o que as suítes exercitam
(e2e: chamadas REAIS registradas pela ponte durante a rodada; SQL: referências em supabase/tests/*.sql; Deno: tests/**/*.ts).
Uso: python3 -I cobertura.py <rotulo_da_rodada_e2e>"""
import glob
import json
import os
import re
import sys
from collections import defaultdict

F = '/tmp/claude-0/-home-user/7dd4fe6b-aed5-5d96-ac70-e25a9d849518/scratchpad/fase0/auditoria-retaguarda'
ROT = sys.argv[1] if len(sys.argv) > 1 else 'base'
app = sorted(set(l.strip() for l in open(f'{F}/app_rpcs_nomes.txt') if l.strip()))
e2e = defaultdict(set)
erros = defaultdict(int)
tabelas = defaultdict(set)
edge = defaultdict(set)
for arq in glob.glob(f'{F}/qa/cov/{ROT}/*.jsonl'):
    s = os.path.basename(arq).replace('.jsonl', '').replace('run_', '')
    for l in open(arq):
        try:
            x = json.loads(l)
        except Exception:
            continue
        if 'rpc' in x:
            e2e[x['rpc']].add(s)
            if x.get('erro'):
                erros[x['rpc']] += 1
        elif 'tabela' in x:
            tabelas[f"{x['tabela']}:{x.get('op')}"].add(s)
        elif 'edge' in x or 'funcao' in x:
            edge[x.get('edge') or x.get('funcao')].add(s)
sql = {os.path.basename(f)[:2]: open(f).read() for f in glob.glob('/home/user/dfp/supabase/tests/*.sql')}
deno = {f: open(f).read() for f in glob.glob('/home/user/dfp/tests/**/*.ts', recursive=True)}
# onde cada RPC é chamada no app (para agrupar por tela/módulo)
fontes = {a: open(f'/home/user/dfp/app/{a}').read().split('\n') for a in ['index.html', 'integracoes.js', 'importador.js']}
modulo_de_linha = {}
for a, ls in fontes.items():
    atual = a
    for i, l in enumerate(ls):
        m = re.match(r'\s{6}const ([A-Z][A-Za-z]+) = \(\(\) => \{', l) or re.match(r'\s{6}(?:async )?function ([A-Za-z]+)\(', l)
        if m:
            atual = m.group(1)
        modulo_de_linha[(a, i + 1)] = atual if a == 'index.html' else a.replace('.js', '')
onde = defaultdict(set)
for a, ls in fontes.items():
    for i, l in enumerate(ls):
        for r in re.findall(r"rpc\(\s*'([a-z_0-9]+)'", l):
            onde[r].add(modulo_de_linha.get((a, i + 1), a))
linhas = []
cont = defaultdict(int)
for r in app:
    pat = re.compile(r'\b' + re.escape(r) + r'\b')
    s = sorted(k for k, v in sql.items() if pat.search(v))
    d = sorted(os.path.basename(k) for k, v in deno.items() if pat.search(v))
    e = sorted(e2e.get(r, []))
    if e and s:
        cls = 'e2e+SQL'
    elif s:
        cls = 'só SQL (tela sem e2e)'
    elif e:
        cls = 'só e2e'
    else:
        cls = 'SEM TESTE'
    cont[cls] += 1
    linhas.append((cls, r, ','.join(sorted(onde.get(r, []))), ','.join(e), ','.join(s), ','.join(d[:2]), erros.get(r, 0)))
linhas.sort()
with open(f'{F}/qa/cobertura_rpcs_{ROT}.tsv', 'w') as fh:
    fh.write('classe\trpc\tmodulo_no_app\tsuites_e2e_que_chamaram\ttestes_sql\ttestes_deno\tchamadas_e2e_com_erro\n')
    for l in linhas:
        fh.write('\t'.join(str(x) for x in l) + '\n')
# agrupamento por módulo do app: quantas RPCs do módulo o e2e exercita
mod = defaultdict(lambda: [0, 0, 0])
for cls, r, m, e, s, d, er in linhas:
    for mm in (m.split(',') if m else ['?']):
        mod[mm][0] += 1
        mod[mm][1] += 1 if e else 0
        mod[mm][2] += 1 if s else 0
with open(f'{F}/qa/cobertura_modulos_{ROT}.tsv', 'w') as fh:
    fh.write('modulo\trpcs\tcom_e2e\tcom_sql\n')
    for k, (n, ne, ns) in sorted(mod.items(), key=lambda x: (x[1][1] / x[1][0], -x[1][0])):
        fh.write(f'{k}\t{n}\t{ne}\t{ns}\n')
print(dict(cont), 'total', len(app))
print('RPCs chamadas no e2e:', len(e2e), '| fora da lista do app (via ponte/fixtures):', sorted(set(e2e) - set(app))[:15])
print('tabelas via REST no e2e:', dict((k, sorted(v)) for k, v in tabelas.items()))
print('edge no e2e:', dict((k, sorted(v)) for k, v in edge.items()))
