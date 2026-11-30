#!/usr/bin/env python3
"""Fase 7 — conferência REAL da legislação por fiscalização: o admin municipal envia uma lei específica de uma área
(texto de teste, fictício), a função leis-ia divide em artigos e classifica (IA quando há chave; senão heurística),
tudo entra na FILA DE REVISÃO (pendente), o fiscal não enxerga o que não foi aprovado, e a aprovação libera.
No fim a lei de teste é apagada (nada fica no município).
Uso: python3 tests/nuvem/checklist_legislacao.py --municipio niteroi --area vigilancia_sanitaria"""
import argparse, hashlib, sys, time
sys.path.insert(0, __import__('os').path.dirname(__file__))
from checklist_planos import ACESSOS, entrar, pedir  # noqa: E402
import re  # noqa: E402

TEXTO = """LEI DE TESTE (FICTÍCIA) — CONFERÊNCIA DA FASE 7
Art. 1º Os estabelecimentos que manipulam alimentos devem manter licença sanitária válida e visível ao público.
Art. 2º Constatada a falta da licença, o responsável será intimado para regularizar no prazo de 30 (trinta) dias.
Parágrafo único. Descumprida a intimação, aplica-se multa de 200 UFIR.
Art. 3º A exposição de produtos com validade vencida sujeita o infrator à autuação imediata, independentemente de prévia intimação, com multa de 500 UFIR e apreensão dos produtos.
Art. 4º Esta lei entra em vigor na data de sua publicação."""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--municipio', default='niteroi')
    ap.add_argument('--area', default='vigilancia_sanitaria')
    a = ap.parse_args()
    senhas = dict(re.findall(r'(\S+@\S+\.dfp-demo\.test)\s+(Dfp-\S+)', open(ACESSOS, encoding='utf-8').read()))
    dom = f'{a.municipio}.dfp-demo.test'
    adm = entrar(f'admin@{dom}', senhas)
    fis = entrar(next(e for e in senhas if e.startswith('fiscal.') and e.endswith(dom)), senhas)
    falhas = []

    def ok(cond, txt):
        print(f"  {'✓' if cond else '✗'} {txt}")
        if not cond:
            falhas.append(txt)

    s, ent = pedir('POST', '/rest/v1/rpc/get_my_entitlements', {}, adm)
    tenant = ent['tenant']['id']
    s, fisc = pedir('GET', f'/rest/v1/tenant_fiscalizacoes?select=tipo_key,ativo&tenant_id=eq.{tenant}', None, adm)
    ativas = sorted(f['tipo_key'] for f in fisc if f['ativo'])
    ok(a.area in ativas, f'fiscalizações ativas no município: {ativas} (área {a.area} incluída)')
    texto = TEXTO + f'\n(execução {int(time.time())})'
    lei = {'tenant_id': tenant, 'escopo': 'especifica_fiscalizacao', 'fiscalizacao_tipo_key': a.area, 'titulo': 'TESTE FASE 7 — lei fictícia de conferência',
           'numero_lei': None, 'ano': None, 'texto_extraido': texto, 'origem': 'upload_manual', 'status_validacao': 'pendente_revisao',
           'sha256_hash': hashlib.sha256(texto.encode()).hexdigest()}
    s, j = pedir('POST', '/rest/v1/tenant_leis?select=id', lei, adm)
    ok(s in (200, 201), f'admin municipal envia a lei específica da área (HTTP {s})')
    if s not in (200, 201):
        print(j)
        sys.exit(1)
    lei_id = (j[0] if isinstance(j, list) else j)['id'] if j else None
    if not lei_id:
        s, j = pedir('GET', f"/rest/v1/tenant_leis?select=id&sha256_hash=eq.{lei['sha256_hash']}", None, adm)
        lei_id = j[0]['id']
    try:
        s, j = pedir('POST', '/functions/v1/leis-ia', {'action': 'classificar', 'tenant_id': tenant, 'lei_id': lei_id}, adm)
        d = j.get('data', {}) if isinstance(j, dict) else {}
        ok(s == 200 and d.get('total_artigos') == 4, f"leis-ia dividiu em artigos e classificou (HTTP {s}, {d.get('total_artigos')} artigos, {d.get('por_ia', 0)} por IA)")
        s, disp = pedir('GET', f'/rest/v1/tenant_lei_dispositivos?select=rotulo,status_validacao,classificado_por,fiscalizacoes_relacionadas,admite_intimacao_previa,prazo_padrao_dias&lei_id=eq.{lei_id}&order=ordem', None, adm)
        por = {x['rotulo']: x for x in disp}
        ok(all(x['status_validacao'] == 'pendente_revisao' for x in disp) and len(disp) == 4, 'todos os artigos entram na FILA DE REVISÃO (pendente_revisao)')
        ok(all(a.area in x['fiscalizacoes_relacionadas'] for x in disp), f'cada artigo vinculado à fiscalização {a.area}')
        a2 = next((x for r_, x in por.items() if '2' in r_), {})
        a3 = next((x for r_, x in por.items() if '3' in r_), {})
        ok(a2.get('admite_intimacao_previa') is True and a2.get('prazo_padrao_dias') == 30, f"Art. 2º: admite intimação prévia, prazo 30 dias ({a2.get('classificado_por')})")
        ok(a3.get('admite_intimacao_previa') is False, f"Art. 3º: autuação imediata (não admite intimação prévia) ({a3.get('classificado_por')})")
        s, vis = pedir('GET', f'/rest/v1/tenant_lei_dispositivos?select=id&lei_id=eq.{lei_id}', None, fis)
        ok(s == 200 and vis == [], f'fiscal NÃO enxerga artigos pendentes de revisão ({len(vis) if isinstance(vis, list) else vis})')
        s, _ = pedir('PATCH', f'/rest/v1/tenant_leis?id=eq.{lei_id}', {'status_validacao': 'ativa'}, adm)
        s2, _ = pedir('PATCH', f'/rest/v1/tenant_lei_dispositivos?lei_id=eq.{lei_id}', {'status_validacao': 'ativo'}, adm)
        s3, vis = pedir('GET', f'/rest/v1/tenant_lei_dispositivos?select=id&lei_id=eq.{lei_id}', None, fis)
        ok(s in (200, 204) and s2 in (200, 204) and isinstance(vis, list) and len(vis) == 4, f'após a aprovação do admin, o fiscal passa a ver os 4 artigos (HTTP {s}/{s2}/{s3})')
    finally:
        # lei ativa não se apaga (regra do banco): primeiro revoga, depois apaga
        pedir('PATCH', f'/rest/v1/tenant_leis?id=eq.{lei_id}', {'status_validacao': 'revogada'}, adm)
        s, _ = pedir('DELETE', f'/rest/v1/tenant_leis?id=eq.{lei_id}', None, adm)
        s2, rest = pedir('GET', f'/rest/v1/tenant_leis?select=id&id=eq.{lei_id}', None, adm)
        ok(rest == [], f'lei de teste revogada e apagada pelo admin (HTTP {s}); lei ativa não pode ser apagada sem revogar — nada fica no município')
    print(f"\n== {'OK' if not falhas else 'FALHOU'}: legislação por fiscalização, {len(falhas)} divergência(s)")
    sys.exit(1 if falhas else 0)


if __name__ == '__main__':
    main()
