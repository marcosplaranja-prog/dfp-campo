#!/usr/bin/env python3
"""Gera a base de conhecimento do chatbot de suporte (MyChatBot ou outro) para UM município.
   python3 scripts/gerar-base-chatbot.py --municipio niteroi-rj [--base app/municipios/niteroi-rj/base-juridica.json]
Saída: build/chatbot/<municipio>.json  →  lista de {id, question, answer}
  man_*  seções do docs/MANUAL-COMPLETO.md (como usar o app)
  inf_*  catálogo de infrações do município: norma, artigo, referência, medida, valores por vigência e
         trecho dos artigos citados
  val_*  tabela de valores por vigência
  lei_*  índice de cada norma (títulos/capítulos e quantidade de artigos)
A base jurídica é a do município (o mesmo JSON que o app usa). Nada de dados pessoais entra aqui."""
import argparse, json, pathlib, re

RAIZ = pathlib.Path(__file__).resolve().parent.parent
TRECHO_ARTIGO = 700      # caracteres por artigo citado (o texto integral fica na aba Leis do app)
MAX_RESPOSTA = 3500


def md_para_texto(t: str) -> str:
    t = re.sub(r"\*\*(.+?)\*\*", r"\1", t)
    t = re.sub(r"(?<!\w)\*(.+?)\*(?!\w)", r"\1", t)
    t = re.sub(r"`([^`]+)`", r"\1", t)
    return re.sub(r"\n{3,}", "\n\n", t).strip()


def secoes_manual():
    texto = (RAIZ / "docs/MANUAL-COMPLETO.md").read_text(encoding="utf-8")
    capitulo, saida = "", []
    for bloco in re.split(r"(?m)^(?=#{2,3} )", texto):
        cab = bloco.split("\n", 1)[0]
        corpo = bloco.split("\n", 1)[1] if "\n" in bloco else ""
        corpo = corpo.replace("\n---", "").strip()
        if cab.startswith("## "):
            capitulo = re.sub(r"^##\s+\d+\.\s*", "", cab).strip()
        elif cab.startswith("### ") and corpo:
            titulo = cab[4:].strip()
            saida.append((titulo, f"[{capitulo}] " + md_para_texto(corpo)))
    return saida


def brl(v):
    return "R$ " + f"{v:,.2f}".replace(",", "X").replace(".", ",").replace("X", ".")


def achar_artigo(doc, num):
    for a in doc.get("articles", []):
        if re.sub(r"[º°o\s]", "", a.get("a", "")) == num:
            return a
    return None


def gerar(municipio: str, base_path: pathlib.Path):
    base = json.loads(base_path.read_text(encoding="utf-8"))
    if base.get("municipio") and base["municipio"] != municipio:
        print(f"aviso: a base informa município '{base['municipio']}', diferente de '{municipio}'")
    docs = {d["id"]: d for d in base.get("legal_docs", [])}
    vig = {v["chave"]: v for v in base.get("vigencias", [])}
    refs = (base.get("ref_values") or {}).get("M", {})
    itens = []

    for i, (t, c) in enumerate(secoes_manual(), 1):
        itens.append({"id": f"man_{i:03d}", "question": t, "answer": c[:MAX_RESPOSTA]})

    for i, p in enumerate(base.get("penalty_catalog", []), 1):
        valores = []
        for chave, v in (refs.get(p.get("ref", ""), {}) or {}).items():
            rot = vig.get(chave, {}).get("rotulo", chave)
            valores.append(f"{rot}: {brl(v)}")
        trechos = []
        doc = docs.get(p.get("lawId", ""), {})
        for num in dict.fromkeys(re.findall(r"Art\.?\s*(\d+)", p.get("art", ""))):
            a = achar_artigo(doc, num)
            if a:
                txt = re.sub(r"\s+", " ", a.get("t", "")).strip()
                trechos.append(f"Art. {a['a']}: {txt[:TRECHO_ARTIGO]}{'…' if len(txt) > TRECHO_ARTIGO else ''}")
        resp = (f"Infração: {p.get('infracao', '')}.\nNorma: {p.get('lei', '')}. Dispositivo: {p.get('art', '')}.\n"
                f"Referência da multa: {p.get('ref', '')}" + (f" ({p['obsRef']})" if p.get("obsRef") else "") + ".\n"
                + (f"Valores por vigência (data do fato): {'; '.join(valores)}.\n" if valores else "")
                + f"Medida usual: {p.get('medida', '')}.\n"
                + ("Texto dos artigos citados:\n" + "\n".join(trechos) + "\n" if trechos else "")
                + "Orientação: confira o enquadramento na aba Leis do app; a decisão é do fiscal responsável.")
        itens.append({"id": f"inf_{i:03d}", "question": f"Infração: {p.get('infracao', '')}", "answer": resp[:MAX_RESPOSTA]})

    linhas = [f"{ref}: " + "; ".join(f"{vig.get(k, {}).get('rotulo', k)} = {brl(v)}" for k, v in vals.items())
              for ref, vals in refs.items()]
    if linhas:
        itens.append({"id": "val_001", "question": "Tabela de valores das referências de multa (M0 a M20) por vigência",
                      "answer": ("Valor aplicado = tabela vigente na DATA DO FATO.\n" + "\n".join(linhas))[:MAX_RESPOSTA]})
    sonora = (base.get("ref_values") or {}).get("MA_SONORA", [])
    if sonora:
        ls = [f"{s['faixa']} ({s['ref']}): " + "; ".join(f"{vig.get(k, {}).get('rotulo', k)} = {brl(s[k])}" for k in vig if k in s) for s in sonora]
        itens.append({"id": "val_002", "question": "Multas ambientais por poluição sonora: valores por faixa de dB(A) acima do limite",
                      "answer": ("Valor por faixa de excesso sobre o limite, conforme a vigência da data do fato.\n" + "\n".join(ls))[:MAX_RESPOSTA]})

    for i, d in enumerate(base.get("legal_docs", []), 1):
        secoes = list(dict.fromkeys(a.get("s", "").strip() for a in d.get("articles", []) if a.get("s", "").strip()))
        resp = (f"{d.get('title', '')} — {len(d.get('articles', []))} dispositivos carregados no sistema ({d.get('year', '')}).\n"
                f"Partes da norma: " + "; ".join(secoes)[:2600] + "\nO texto integral, artigo por artigo, está na aba Leis do app.")
        itens.append({"id": f"lei_{i:03d}", "question": f"Índice da norma: {d.get('title', '')}", "answer": resp[:MAX_RESPOSTA]})
    return itens


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--municipio", required=True)
    ap.add_argument("--base", default="")
    a = ap.parse_args()
    a.base = a.base or str(RAIZ / "app/municipios" / a.municipio / "base-juridica.json")
    itens = gerar(a.municipio, pathlib.Path(a.base))
    out = RAIZ / "build/chatbot" / f"{a.municipio}.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(itens, ensure_ascii=False, indent=1), encoding="utf-8")
    tam = sum(len(x["answer"]) for x in itens)
    print(f"ok: {out.relative_to(RAIZ)} — {len(itens)} itens, {tam} caracteres "
          f"({sum(x['id'].startswith('man_') for x in itens)} do manual, {sum(x['id'].startswith('inf_') for x in itens)} infrações)")
