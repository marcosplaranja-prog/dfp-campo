#!/usr/bin/env python3
"""Reconferência de segurança 4 (I12), chamado pelo teste SQL 21: o .dockerignore da raiz do pacote.
O "docker compose build app" manda ao Docker a raiz do pacote como contexto (deploy/docker-compose.dfp.yml: context ../..). Sem
.dockerignore iam junto os .env, o deploy/supabase/ (segredos do Supabase) e o deploy/backups/ (cópias do banco, do .env e do crontab).
Confere, SEM Docker, com a mesma regra de casamento do Docker (moby/patternmatcher, a do BuildKit — "MatchesOrParentMatches"):
  1. tudo o que o deploy/app/Dockerfile copia (cada COPY; as pastas arquivo por arquivo) continua no contexto;
  2. segredos, cópias e o que não é do app ficam fora (só NOMES de caminho são conferidos: nenhum arquivo é lido).
uso: python3 -I supabase/tests/21_dockerignore.py [raiz do repositório]   → última linha "ok N/N" ou "FALHOU N/M: <casos>"
"""
import os
import re
import sys

RAIZ = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))


def ler_padroes(texto):
    """como o moby (ignorefile.ReadAll + patternmatcher.New): comentário só com # no começo da linha; espaços das pontas saem;
    "!" é exceção; o caminho é limpo (filepath.Clean) e relativo à raiz do contexto"""
    pads = []
    for linha in texto.splitlines():
        if linha.startswith('#'):
            continue
        p = linha.strip()
        if not p:
            continue
        excecao = p.startswith('!')
        if excecao:
            p = p[1:].strip()
        p = os.path.normpath(p) if p else p
        if len(p) > 1 and p.startswith('/'):
            p = p[1:]
        pads.append((excecao, re.compile(regex_do_padrao(p))))
    return pads


def regex_do_padrao(p):
    """patternmatcher.Pattern.compile: ** = qualquer número de pastas (o "/" seguinte é comido); * e ? não passam de "/"; \\ escapa"""
    r, i = '^', 0
    while i < len(p):
        c = p[i]
        if c == '*':
            if i + 1 < len(p) and p[i + 1] == '*':
                i += 2
                if i < len(p) and p[i] == '/':
                    i += 1
                r += '.*' if i >= len(p) else '(.*/)?'
                continue
            r += '[^/]*'
        elif c == '?':
            r += '[^/]'
        elif c == '\\':
            if i + 1 < len(p):
                i += 1
                r += re.escape(p[i])
            else:
                r += re.escape('\\')
        elif c in '[]':
            r += c
        else:
            r += re.escape(c)
        i += 1
    return r + '$'


def excluido(pads, caminho):
    """patternmatcher.MatchesOrParentMatches: o padrão vale para o caminho ou para qualquer pasta acima dele; o último que casa decide"""
    pai = os.path.dirname(caminho)
    partes = pai.split('/') if pai else []
    casou = False
    for excecao, rx in pads:
        if excecao != casou:
            continue
        m = bool(rx.match(caminho))
        if not m and pai:
            m = any(rx.match('/'.join(partes[:i + 1])) for i in range(len(partes)))
        if m:
            casou = not excecao
    return casou


def origens_do_dockerfile(texto):
    """as origens de cada COPY/ADD do Dockerfile (sem --from: essas vêm de outro estágio, não do contexto)"""
    out = []
    for linha in texto.splitlines():
        partes = linha.split()
        if len(partes) >= 3 and partes[0].upper() in ('COPY', 'ADD') and not any(x.startswith('--from') for x in partes[1:]):
            args = [x for x in partes[1:] if not x.startswith('--')]
            out += [os.path.normpath(a).lstrip('/') for a in args[:-1]]
    return out


# nomes que o .dockerignore TEM de tirar mesmo dentro das pastas que o Dockerfile copia (nunca entram na imagem)
SIGILOSO = re.compile(r'(^|/)\.env(\.local)?$|\.CONFIDENCIAL\.')


def main():
    n_ok, n_tot, falhas = 0, 0, []

    def confere(cond, desc):
        nonlocal n_ok, n_tot
        n_tot += 1
        if cond:
            n_ok += 1
            print('  ok  ', desc)
        else:
            falhas.append(desc)
            print('  FALHOU', desc)

    arq = os.path.join(RAIZ, '.dockerignore')
    confere(os.path.isfile(arq), '.dockerignore na raiz do pacote (o contexto do build do app)')
    if not os.path.isfile(arq):
        print(f'FALHOU {n_ok}/{n_tot}: ' + ' '.join(f'[{f}]' for f in falhas))
        return 1
    pads = ler_padroes(open(arq, encoding='utf-8').read())
    df = open(os.path.join(RAIZ, 'deploy', 'app', 'Dockerfile'), encoding='utf-8').read()
    origens = origens_do_dockerfile(df)
    confere(sorted(origens) == sorted(['deploy/app/nginx.conf', 'app', 'supabase/templates', 'deploy/app/gerar-config.sh']),
            f'o Dockerfile copia deploy/app/nginx.conf, app/, supabase/templates/ e deploy/app/gerar-config.sh ({origens})')

    # 1. tudo o que o Dockerfile copia continua no contexto (arquivo por arquivo; só o sigiloso fica de fora de propósito)
    fora, n_arq = [], 0
    for o in origens:
        cam = os.path.join(RAIZ, o)
        if not os.path.exists(cam):
            fora.append(o + ' (não existe)')
            continue
        if excluido(pads, o):
            fora.append(o)
        if os.path.isdir(cam):
            for base, dirs, arqs in os.walk(cam):
                for a in arqs:
                    rel = os.path.relpath(os.path.join(base, a), RAIZ).replace(os.sep, '/')
                    n_arq += 1
                    if excluido(pads, rel) and not SIGILOSO.search(rel):
                        fora.append(rel)
        else:
            n_arq += 1
    confere(not fora and n_arq > 10, f'nada que o Dockerfile copia fica fora do contexto ({n_arq} arquivos conferidos; fora: {fora[:8]})')

    # 2. segredos, cópias e o que não é do app ficam fora
    devem_sair = ['deploy/.env', '.env', 'deploy/supabase', 'deploy/supabase/.env', 'deploy/supabase/docker-compose.yml',
                  'deploy/supabase/volumes/db/data/PG_VERSION', 'deploy/backups', 'deploy/backups/2026-12-04_0300/dfp.sql.gz',
                  'deploy/backups/2026-12-04_0300/.env', 'deploy/backups/crontab-20261204-031700.txt', 'supabase/functions/.env',
                  'supabase/functions/.env.local', 'app/.env', 'agente/.env', 'ACESSOS-DEMO.CONFIDENCIAL.txt', 'docs/x.CONFIDENCIAL.md',
                  'app/municipios/x.CONFIDENCIAL.json', 'build', 'build/ci-logs/sql.log', 'node_modules/x/index.js',
                  'agente/node_modules/x/mod.js', '.git/HEAD', '.git', 'tests/e2e/__pycache__/x.pyc']
    ficaram = [c for c in devem_sair if not excluido(pads, c)]
    confere(not ficaram, f'segredos (.env, deploy/supabase/, *.CONFIDENCIAL.*), cópias (deploy/backups/), build/, node_modules/ e .git/ '
                         f'ficam fora do contexto ({len(devem_sair)} caminhos; ficaram: {ficaram})')

    # 3. a própria regra (sanidade do casamento, como o Docker): exceção depois da exclusão, pasta exclui o que está dentro
    t = ler_padroes('a\n!a/b.txt\n**/*.log\n')
    confere(excluido(t, 'a/c.txt') and not excluido(t, 'a/b.txt') and excluido(t, 'x/y/z.log') and excluido(t, 'z.log')
            and not excluido(t, 'x/z.logs'), 'casamento como o do Docker (pasta, exceção "!", "**")')

    if n_ok == n_tot:
        print(f'ok {n_ok}/{n_tot}')
        return 0
    print(f'FALHOU {n_ok}/{n_tot}: ' + ' '.join(f'[{f}]' for f in falhas))
    return 1


if __name__ == '__main__':
    sys.exit(main())
