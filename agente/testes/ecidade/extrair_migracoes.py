#!/usr/bin/env python3
# -*- coding: utf-8 -*-
r"""
Extrai, SEM INVENTAR, o SQL executado pelo método up() das migrações oficiais
do e-Cidade (arquivos PHP do Laravel em ecidade/database/migrations/) e grava
um .sql por migração em migracoes_2024/, na ordem cronológica.

Uso:
    python3 -I extrair_migracoes.py <clone_do_ecidade> <pasta_saida>

<clone_do_ecidade> é a raiz do clone (a pasta que contém database/migrations).

Regras de extração (as mesmas do PHP):
  * só o caminho de up(): o próprio up() e os métodos chamados por ele com
    $this->metodo(), na ordem das chamadas (down()/rollback*() nunca);
  * cada heredoc (<<<ID ... ID) e cada string entre aspas duplas passada a
    DB::statement(...) / DB::unprepared(...) / ->exec(...) é um bloco executado;
  * os escapes de string dupla do PHP são aplicados (\\ \$ \" \n \t \r \v \e \f,
    octal e \x), como o PHP faria antes de mandar o texto ao PostgreSQL;
  * interpolação de variável PHP ($var, {$var}) não é suportada: se aparecer,
    a extração FALHA (o texto enviado ao banco dependeria de valor em tempo de
    execução e não pode ser reproduzido fielmente).
Os arquivos PHP estão em LATIN1; a saída é gravada em UTF-8 (psql converte).
"""
import os
import re
import sys

# Migrações oficiais posteriores ao dump (2022_12_29) que alteram objetos usados
# pelo pacote dfp_integracao (CRITICA.md E10; SINTESE §8.1; D3).
MANIFESTO = [
    "2023_03_17_090915_M23826_ajuste_trigger_fc_arrecad_alt.php",
    "2023_03_28_080952_M22797_adicionar_campos_tabela_informacao_debito.php",
    "2023_04_06_094712_M24044_ajusta_pl_fc_arrecad_informacaodebito.php",
    "2023_04_19_221121_M24178_ajuste_cgmfisico.php",
    "2023_05_08_162328_M24377_ajuste_cgmendereco.php",
    "2023_06_02_141256_M23682_ajuste_fc_calcula.php",
    "2023_09_06_161727_M25522_adicionar_campos_log_diversos.php",
    "2023_09_14_165324_M25088_tg_cgmendereco.php",
    "2023_10_27_110427_M25294_adicionar_campos_numpref.php",
    "2023_11_08_125810_M25294_fc_calcula_encargos_unica.php",
    "2024_01_03_145310_M26791_adiciona_ajustes_fc_calcula.php",
    "2024_06_27_082114_M28291_ajusta_fc_issbase_numcgm_alt.php",
    "2024_09_25_152637_m29036_alterando_pl_fc_origem_numpre.php",
    "2024_11_19_094616_m29329_create_column_k03_tipoinscricao.php",
    "2024_11_28_092814_m29329_create_table_vinculoreceitaprocedencia.php",
]

RE_METODO = re.compile(r"^[ \t]*(?:(?:public|private|protected|static)[ \t]+)+function[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(", re.M)


def metodos(fonte):
    """Devolve {nome: corpo} (corpo = do nome até a próxima declaração)."""
    pos = [(m.group(1), m.start()) for m in RE_METODO.finditer(fonte)]
    res = {}
    for i, (nome, ini) in enumerate(pos):
        fim = pos[i + 1][1] if i + 1 < len(pos) else len(fonte)
        res[nome] = fonte[ini:fim]
    return res


def escapes_php(s, origem):
    """Aplica os escapes de string entre aspas duplas / heredoc do PHP."""
    out = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == "\\" and i + 1 < n:
            d = s[i + 1]
            simples = {"n": "\n", "t": "\t", "r": "\r", "v": "\v", "e": "\x1b",
                       "f": "\f", "\\": "\\", "$": "$", '"': '"'}
            if d in simples:
                out.append(simples[d])
                i += 2
                continue
            m = re.match(r"[0-7]{1,3}", s[i + 1:])
            if m:
                out.append(chr(int(m.group(0), 8) & 0xFF))
                i += 1 + len(m.group(0))
                continue
            m = re.match(r"x([0-9A-Fa-f]{1,2})", s[i + 1:])
            if m:
                out.append(chr(int(m.group(1), 16)))
                i += 1 + len(m.group(0))
                continue
            out.append(c)  # barra que não é escape fica como está (ex.: \')
            i += 1
            continue
        if c == "$" and i + 1 < n and (s[i + 1].isalpha() or s[i + 1] == "_"):
            raise SystemExit("interpolação PHP não suportada em %s: %r" % (origem, s[i:i + 30]))
        if c == "{" and i + 1 < n and s[i + 1] == "$":
            raise SystemExit("interpolação PHP não suportada em %s: %r" % (origem, s[i:i + 30]))
        out.append(c)
        i += 1
    return "".join(out)


RE_HEREDOC = re.compile(r"<<<\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1[ \t]*\r?\n")
RE_CHAMADA_STR = re.compile(r"(?:DB::statement|DB::unprepared|->exec)\s*\(\s*\"")
RE_THIS = re.compile(r"\$this->([A-Za-z_][A-Za-z0-9_]*)\s*\(")


def blocos_do_corpo(corpo, todos, origem, visitados):
    """Percorre o corpo na ordem do texto: heredocs, strings em chamadas e $this->x()."""
    blocos = []
    i = 0
    while i < len(corpo):
        candidatos = []
        m1 = RE_HEREDOC.search(corpo, i)
        if m1:
            candidatos.append((m1.start(), "h", m1))
        m2 = RE_CHAMADA_STR.search(corpo, i)
        if m2:
            candidatos.append((m2.start(), "s", m2))
        m3 = RE_THIS.search(corpo, i)
        if m3:
            candidatos.append((m3.start(), "m", m3))
        if not candidatos:
            break
        candidatos.sort(key=lambda x: x[0])
        _, tipo, m = candidatos[0]
        if tipo == "h":
            nowdoc = m.group(1) == "'"
            ident = m.group(2)
            ini = m.end()
            fim_re = re.compile(r"^[ \t]*" + re.escape(ident) + r"(?![A-Za-z0-9_])", re.M)
            mf = fim_re.search(corpo, ini)
            if not mf:
                raise SystemExit("heredoc %s sem fim em %s" % (ident, origem))
            texto = corpo[ini:mf.start()]
            if texto.endswith("\n"):
                texto = texto[:-1]
            # heredoc flexível (PHP 7.3+): remove a indentação do marcador de fim
            recuo = corpo[mf.start():mf.end()][:-len(ident)]
            if recuo:
                linhas = texto.split("\n")
                texto = "\n".join(l[len(recuo):] if l.startswith(recuo) else l for l in linhas)
            blocos.append(texto if nowdoc else escapes_php(texto, origem))
            i = mf.end()
        elif tipo == "s":
            j = m.end()
            buf = []
            while j < len(corpo):
                if corpo[j] == "\\" and j + 1 < len(corpo):
                    buf.append(corpo[j:j + 2])
                    j += 2
                    continue
                if corpo[j] == '"':
                    break
                buf.append(corpo[j])
                j += 1
            blocos.append(escapes_php("".join(buf), origem))
            i = j + 1
        else:
            nome = m.group(1)
            if nome in ("execute", "executeQuery"):
                i = m.end()  # executor genérico: o texto já foi capturado no heredoc
                continue
            if nome.lower().startswith(("down", "rollback")):
                raise SystemExit("up() chama método de reversão %s em %s" % (nome, origem))
            if nome not in todos:
                raise SystemExit("método %s não encontrado em %s" % (nome, origem))
            if nome in visitados:
                raise SystemExit("recursão em %s (%s)" % (nome, origem))
            blocos.extend(blocos_do_corpo(todos[nome], todos, origem, visitados | {nome}))
            i = m.end()
    return blocos


def extrair(caminho):
    with open(caminho, "rb") as f:
        fonte = f.read().decode("latin-1")
    todos = metodos(fonte)
    if "up" not in todos:
        raise SystemExit("sem up() em %s" % caminho)
    # o corpo de up() vai só até a primeira declaração de método seguinte
    return blocos_do_corpo(todos["up"], todos, os.path.basename(caminho), {"up"})


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    raiz, saida = sys.argv[1], sys.argv[2]
    pasta = os.path.join(raiz, "database", "migrations")
    os.makedirs(saida, exist_ok=True)
    for n, nome in enumerate(MANIFESTO, start=1):
        caminho = os.path.join(pasta, nome)
        blocos = extrair(caminho)
        migracao = nome[:-4]
        destino = os.path.join(saida, "%02d_%s.sql" % (n, migracao))
        with open(destino, "w", encoding="utf-8", newline="\n") as f:
            f.write("-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.\n")
            f.write("-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/%s\n" % nome)
            f.write("-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.\n")
            f.write("-- Codificação original LATIN1, convertida para UTF-8.\n\n")
            for k, b in enumerate(blocos, start=1):
                f.write("-- ---- bloco %d ----\n" % k)
                f.write(b.rstrip() + "\n")
                if not b.rstrip().endswith(";"):
                    f.write(";\n")
                f.write("\n")
            f.write("insert into public.migrations (migration, batch)\n")
            f.write("select '%s', coalesce(max(batch), 0) + 1 from public.migrations\n" % migracao)
            f.write(" where not exists (select 1 from public.migrations where migration = '%s');\n" % migracao)
        print("ok %s (%d blocos)" % (destino, len(blocos)))


if __name__ == "__main__":
    main()
