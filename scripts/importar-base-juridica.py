#!/usr/bin/env python3
"""Importa a base jurídica de um município (app/municipios/<id>/base-juridica.json) para as tabelas normativas
da Central de Legislação (tenant_leis + tenant_lei_dispositivos). Gera SQL idempotente (pode rodar de novo).

   python3 scripts/importar-base-juridica.py --municipio niteroi-rj [--saida build/leis_niteroi-rj.sql]
   psql "$DATABASE_URL" -f build/leis_niteroi-rj.sql          (ou cole no SQL Editor)

As normas do pacote já foram conferidas pela equipe do município: entram EM VIGOR (status ativa/ativo),
com classificado_por = 'importacao'. Leis novas continuam entrando pela Central (envio ou busca automática),
sempre pela fila de aprovação. Só legislação pública: nada de dados pessoais."""
import argparse, hashlib, json, pathlib, re, unicodedata

RAIZ = pathlib.Path(__file__).resolve().parent.parent


def sem_acento(t: str) -> str:
    return unicodedata.normalize("NFD", t).encode("ascii", "ignore").decode().lower()


# fiscalização de cada norma, pelo nome (o código tributário vale para o município inteiro)
REGRAS = [
    (r"tribut", None),
    (r"ambient|meio ambiente", "meio_ambiente"),
    (r"urban|obra|edifica|parcelamento", "obras"),
    (r"sanit", "vigilancia_sanitaria"),
    (r"postura|som|ruido", "posturas"),
]


def fiscalizacao_da_norma(d) -> str | None:
    t = sem_acento(f"{d.get('title', '')} {d.get('short', '')}")
    for padrao, chave in REGRAS:
        if re.search(padrao, t):
            return chave
    return None


def relacionadas(d, chave):
    t = sem_acento(f"{d.get('title', '')} {d.get('short', '')}")
    rel = [chave] if chave else []
    if re.search(r"\bsom\b|ruido|sonor", t) and "meio_ambiente" not in rel:
        rel.append("meio_ambiente")
    return rel


def q(v) -> str:
    if v is None:
        return "null"
    return "'" + str(v).replace("'", "''") + "'"


def arr(lst) -> str:
    return "array[" + ", ".join(q(x) for x in lst) + "]::text[]" if lst else "'{}'::text[]"


def gerar(municipio: str, base: dict) -> str:
    out = [f"-- Gerado por scripts/importar-base-juridica.py — município {municipio}. Idempotente.",
           "begin;",
           "do $$ begin",
           f"  if not exists (select 1 from public.tenants where slug = {q(municipio)}) then",
           f"    raise exception 'DFP: município {municipio} sem cadastro comercial (rode a migração da Fase 1 e o arquivo do município)';",
           "  end if;",
           "end $$;"]
    for d in base.get("legal_docs", []):
        chave = fiscalizacao_da_norma(d)
        m = re.search(r"n[º°o]\s*([\d.]+)\s*/\s*(\d{4})", d.get("title", ""), re.I)
        numero = m.group(1).replace(".", "") if m else None
        ano = int(m.group(2)) if m else None
        canon = json.dumps(d, ensure_ascii=False, sort_keys=True).encode()
        sha = hashlib.sha256(canon).hexdigest()
        texto = "\n".join(f"Art. {a.get('a', '')} {a.get('t', '')}" for a in d.get("articles", []))
        escopo = "especifica_fiscalizacao" if chave else "geral_municipio"
        out.append(f"-- {d.get('title', '')}: {len(d.get('articles', []))} dispositivos")
        out.append(
            "insert into public.tenant_leis (tenant_id, escopo, fiscalizacao_tipo_key, titulo, numero_lei, ano, ementa, arquivo_url,"
            " texto_extraido, origem, status_validacao, sha256_hash)\n"
            f"select t.id, {q(escopo)}, {q(chave)}, {q(d.get('title', '')[:300])}, {q(numero)}, {ano if ano else 'null'},"
            f" {q('Importada do pacote do município (' + str(d.get('year', '')) + ')')}, {q('municipios/' + municipio + '/base-juridica.json#' + d.get('id', ''))},"
            f" {q(texto)}, 'upload_manual', 'ativa', {q(sha)}\n"
            f"  from public.tenants t where t.slug = {q(municipio)}\n"
            "   and not exists (select 1 from public.tenant_leis l where l.tenant_id = t.id and l.sha256_hash = " + q(sha) + ");")
        rel = relacionadas(d, chave)
        vistos, linhas = set(), []
        for i, a in enumerate(d.get("articles", []), 1):
            rot = f"Art. {a.get('a', '').strip()}"
            if rot in vistos:
                rot = f"{rot} ({i})"
            vistos.add(rot)
            linhas.append(f"({q(rot)}, {q((a.get('s') or '')[:200])}, {q(a.get('t') or '')}, {i})")
        for k in range(0, len(linhas), 200):
            out.append(
                "insert into public.tenant_lei_dispositivos (lei_id, tipo, rotulo, secao, texto, ordem, fiscalizacoes_relacionadas,"
                " status_validacao, classificado_por)\n"
                f"select l.id, 'artigo', v.rotulo, v.secao, v.texto, v.ordem, {arr(rel)}, 'ativo', 'importacao'\n"
                f"  from public.tenant_leis l join public.tenants t on t.id = l.tenant_id and t.slug = {q(municipio)}\n"
                f"  cross join (values\n    " + ",\n    ".join(linhas[k:k + 200]) + "\n  ) as v(rotulo, secao, texto, ordem)\n"
                f" where l.sha256_hash = {q(sha)}\n"
                "on conflict (lei_id, rotulo) do nothing;")
    out.append("commit;")
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--municipio", required=True)
    ap.add_argument("--base", default="")
    ap.add_argument("--saida", default="")
    a = ap.parse_args()
    if not re.fullmatch(r"[a-z0-9-]{2,40}", a.municipio):
        raise SystemExit("município inválido")
    base_path = pathlib.Path(a.base or RAIZ / "app/municipios" / a.municipio / "base-juridica.json")
    base = json.loads(base_path.read_text(encoding="utf-8"))
    sql = gerar(a.municipio, base)
    saida = pathlib.Path(a.saida or RAIZ / "build" / f"leis_{a.municipio}.sql")
    saida.parent.mkdir(parents=True, exist_ok=True)
    saida.write_text(sql, encoding="utf-8")
    n = sum(len(d.get("articles", [])) for d in base.get("legal_docs", []))
    print(f"ok: {saida} — {len(base.get('legal_docs', []))} normas, {n} dispositivos ({len(sql) // 1024} KB)")
