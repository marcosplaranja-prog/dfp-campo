#!/usr/bin/env python3
"""Fase 7 — conferência REAL (Supabase de demonstração) de que o plano manda no banco e nas Edge Functions.
Entra como admin, coordenador e fiscal de um município e, para cada módulo, chama o que a tela chamaria:
com o módulo contratado a chamada funciona; sem ele o banco recusa (RLS/42501) e a Edge Function devolve 403.

Uso:  python3 tests/nuvem/checklist_planos.py --municipio sao-paulo --esperado essencial|gestao|todos
Senhas: lidas do arquivo local ACESSOS-DEMO.CONFIDENCIAL.txt (fora do git). Não grava nada além do registro de uso da IA."""
import argparse, json, os, re, sys, urllib.error, urllib.request

URL = os.environ.get('DFP_URL', 'https://uzvcibmiuaocljzdldti.supabase.co')
CHAVE = os.environ.get('DFP_CHAVE', 'sb_publishable_9a4BYNyWeh4erRCcwu9tsw_62XNTsFV')
ACESSOS = os.path.join(os.path.dirname(__file__), '..', '..', 'ACESSOS-DEMO.CONFIDENCIAL.txt')
PLANOS = {
    'essencial': {'campo_core'},
    'gestao': {'campo_core', 'painel_gestor', 'dossie_reincidencia', 'ciencia_revistoria', 'ia_enquadramento'},
    'todos': {'campo_core', 'painel_gestor', 'dossie_reincidencia', 'ciencia_revistoria', 'ia_enquadramento', 'portal_autorregularizacao',
              'contencioso', 'roteirizacao_campanhas', 'multi_fiscalizacoes', 'api_webhooks', 'apreensao_deposito', 'escalas_ferias',
              'integracao_ecidade', 'integracao_sei'},   # v2.14.0: 12 → 14 módulos
}


def pedir(metodo, caminho, corpo=None, token=None):
    r = urllib.request.Request(URL + caminho, method=metodo, data=None if corpo is None else json.dumps(corpo).encode(),
                               headers={'apikey': CHAVE, 'Authorization': 'Bearer ' + (token or CHAVE), 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(r, timeout=90) as x:
            return x.status, json.loads(x.read() or b'null')
    except urllib.error.HTTPError as e:
        corpo = e.read().decode(errors='replace')
        try:
            return e.code, json.loads(corpo)
        except ValueError:
            return e.code, corpo


def entrar(email, senhas):
    s, j = pedir('POST', '/auth/v1/token?grant_type=password', {'email': email, 'password': senhas[email]})
    assert s == 200, (email, s)
    return j['access_token']


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--municipio', default='sao-paulo')
    ap.add_argument('--esperado', choices=PLANOS, required=True)
    a = ap.parse_args()
    senhas = dict(re.findall(r'(\S+@\S+\.dfp-demo\.test)\s+(Dfp-\S+)', open(ACESSOS, encoding='utf-8').read()))
    dom = f'{a.municipio}.dfp-demo.test'
    fiscal_email = next(e for e in senhas if e.startswith('fiscal.') and e.endswith(dom))
    adm, coord, fis = (entrar(f'admin@{dom}', senhas), entrar(f'coord@{dom}', senhas), entrar(fiscal_email, senhas))
    ligado = PLANOS[a.esperado]
    falhas = []

    def conferir(modulo, descricao, ok_quando_ligado, recusa_quando_desligado):
        esperado = modulo in ligado
        passou = ok_quando_ligado if esperado else recusa_quando_desligado
        print(f"  {'✓' if passou else '✗'} [{modulo}{'' if esperado else ' — fora do plano'}] {descricao}")
        if not passou:
            falhas.append(f'{modulo}: {descricao}')

    s, ent = pedir('POST', '/rest/v1/rpc/get_my_entitlements', {}, fis)
    efetivos = {k for k, v in ent['features'].items() if v['enabled']}
    print(f"Município {ent['tenant']['name']} — plano {ent['tenant']['plan_name']} — módulos efetivos: {len(efetivos)}")
    conferir('campo_core', 'direitos do usuário = matriz do plano esperado', efetivos == ligado, efetivos == ligado)

    def rpc(token, nome, corpo):
        s, j = pedir('POST', f'/rest/v1/rpc/{nome}', corpo, token)
        return s, j

    def ia_liberada(s, j):
        # 200 = respondeu; 503 "não configurada" = passou pela trava do módulo e só falta a chave do provedor de IA
        return s == 200 or (s == 503 and 'configur' in json.dumps(j, ensure_ascii=False))

    def recusado(s, j):
        return s in (400, 401, 403) and ('42501' in json.dumps(j) or 'não incluído' in json.dumps(j, ensure_ascii=False) or 'plano' in json.dumps(j, ensure_ascii=False))

    s, j = pedir('GET', '/rest/v1/dfp_demandas?select=id&limit=1', None, fis)
    conferir('campo_core', f'fiscal lê as próprias demandas (HTTP {s})', s == 200, False)

    s, j = rpc(coord, 'dfp_painel_fiscais', {'p': {}})
    conferir('painel_gestor', f'Demandas por Fiscal (dfp_painel_fiscais) — HTTP {s}', s == 200, recusado(s, j))
    s, j = rpc(coord, 'dfp_portal_fila', {})
    conferir('portal_autorregularizacao', f'fila do portal — HTTP {s}', s == 200, recusado(s, j))
    s, j = rpc(coord, 'dfp_contencioso_painel', {})
    conferir('contencioso', f'painel do contencioso — HTTP {s}', s == 200, recusado(s, j))
    s, j = rpc(coord, 'dfp_custodia_painel', {})
    conferir('apreensao_deposito', f'painel de custódia — HTTP {s}', s == 200, recusado(s, j))
    s, j = rpc(fis, 'dfp_ferias_calendario', {})
    conferir('escalas_ferias', f'calendário de férias — HTTP {s}', s == 200, recusado(s, j))
    for tabela, modulo in [('dfp_ferias', 'escalas_ferias'), ('dfp_apreensoes', 'apreensao_deposito'), ('dfp_contencioso', 'contencioso'),
                           ('dfp_portal_envios', 'portal_autorregularizacao'), ('dfp_ciencias', 'ciencia_revistoria')]:
        s, j = pedir('GET', f'/rest/v1/{tabela}?select=id&limit=50', None, coord)
        vazio = s == 200 and j == []
        conferir(modulo, f'RLS em {tabela}: HTTP {s}, {len(j) if isinstance(j, list) else "-"} linha(s)', s == 200, vazio or s in (401, 403))

    # Edge Functions: IA de enquadramento (fiscal) e busca automática de leis (admin)
    s, j = pedir('POST', '/functions/v1/ler-documento', {'action': 'consultar_multa', 'infracao': 'Mesas e cadeiras na calçada sem autorização.',
                                                        'situacao': '1ª vistoria', 'data_fato': '2026-11-30'}, fis)
    conferir('ia_enquadramento', f'IA de enquadramento (ler-documento) — HTTP {s}{" (IA sem chave: " + str(j.get("error", ""))[:40] + ")" if s == 503 and isinstance(j, dict) else ""}', ia_liberada(s, j), s == 403)
    s, j = pedir('POST', '/functions/v1/leis-ia', {'action': 'buscar', 'fiscalizacao_tipo_key': 'posturas'}, adm)
    conferir('ia_enquadramento', f'busca automática de leis por IA (leis-ia) — HTTP {s}{" (IA sem chave: " + str(j.get("error", ""))[:40] + ")" if s == 503 and isinstance(j, dict) else ""}', ia_liberada(s, j), s == 403)
    s, j = pedir('POST', '/functions/v1/ler-documento', {'action': 'analise_gerencial', 'estatisticas': {'total': 1}}, coord)
    conferir('painel_gestor', f'análise gerencial por IA — HTTP {s}{" (IA sem chave: " + str(j.get("error", ""))[:40] + ")" if s == 503 and isinstance(j, dict) else ""}', ia_liberada(s, j), s == 403)
    s, j = pedir('POST', '/functions/v1/ferias', {'action': 'emitir_ci', 'pedido_id': '00000000-0000-4000-8000-000000000000'}, fis)
    conferir('escalas_ferias', f'Edge Function de férias — HTTP {s} (404 = módulo ok, pedido inexistente)', s == 404, s == 403)

    print(f"\n== {'OK' if not falhas else 'FALHOU'}: plano esperado '{a.esperado}', {len(falhas)} divergência(s)")
    sys.exit(1 if falhas else 0)


if __name__ == '__main__':
    main()
