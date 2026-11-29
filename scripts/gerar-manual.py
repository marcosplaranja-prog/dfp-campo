#!/usr/bin/env python3
"""Gera docs/MANUAL-DO-APP.md = docs/manual/MANUAL-BASE.md + Perguntas frequentes de app/data/faq.json.
A FAQ tem uma fonte só (faq.json): o app mostra a mesma no botão Ajuda.   python3 scripts/gerar-manual.py"""
import json, re, pathlib
raiz = pathlib.Path(__file__).resolve().parent.parent
faq = json.loads((raiz / "app/data/faq.json").read_text(encoding="utf-8"))
PERFIS = {"todos": "todos", "fiscal": "fiscal", "chefia": "chefia", "admin": "admin"}
def md(html: str) -> str:
    t = re.sub(r"</?strong>", "**", html)
    t = t.replace("&amp;", "&")
    return re.sub(r"<[^>]+>", "", t)
partes = [(raiz / "docs/manual/MANUAL-BASE.md").read_text(encoding="utf-8").rstrip(), "", "## 10. Perguntas frequentes", ""]
for c in faq["categorias"]:
    itens = [p for p in faq["perguntas"] if p["cat"] == c["id"]]
    if not itens: continue
    partes += [f"### {c['titulo']}", ""]
    for p in itens:
        quem = ", ".join(PERFIS[x] for x in p["perfis"])
        partes += [f"**{p['p']}** _(para: {quem})_  ", md(p["r"]), ""]
partes.append(f"_FAQ versão {faq['versao']} — gerada de app/data/faq.json._")
(raiz / "docs/MANUAL-DO-APP.md").write_text("\n".join(partes) + "\n", encoding="utf-8")
print("ok: docs/MANUAL-DO-APP.md", len(faq["perguntas"]), "perguntas")
