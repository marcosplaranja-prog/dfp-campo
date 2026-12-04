#!/usr/bin/env python3
"""Ponte de TESTE: emula o mínimo de PostgREST/Auth/Storage do Supabase sobre um Postgres local,
executando cada chamada com o papel 'authenticated' (ou 'anon') e o 'sub' do usuário — ou seja,
com a RLS, as funções e os gatilhos REAIS da migração. Só para testes automatizados locais."""
import json
import re
import secrets
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import os
PG = ['psql', '-h', os.environ.get('PGHOST', '/tmp'), '-p', os.environ.get('PGPORT', '5433'), '-U', os.environ.get('PGUSER', 'postgres'), '-d', sys.argv[1] if len(sys.argv) > 1 else 'dfp_e2e',
      '-At', '-q', '-X']
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8766
IDENT = re.compile(r'^[a-z_][a-z0-9_]*$')
SENHAS = {}           # email -> senha (Auth simulado)
OTP_PENDENTE = {}     # email -> código
CHAMADAS = []         # registro para asserções do teste
CONTEUDO = {}         # (bucket, path) -> conteúdo base64 do Storage simulado (gravação única)


def q(v):
    tag = '$q' + secrets.token_hex(4) + '$'
    return f"{tag}{v}{tag}"


def run_sql(sql, sub=None, role='authenticated'):
    script = '\\set ON_ERROR_STOP 1\n\\set VERBOSITY verbose\nbegin;\n'
    if role:
        script += f'set local role {role};\n'
    if sub:
        script += f"select set_config('request.jwt.claim.sub', {q(sub)}, true) as _x \\gset\n"
    script += sql + ';\ncommit;\n'
    p = subprocess.run(PG, input=script, capture_output=True, text=True)
    if p.returncode != 0:
        m = re.search(r'ERROR:\s+([0-9A-Z]{5}):\s+(.*)', p.stderr)
        err = {'code': m.group(1) if m else 'XX000', 'message': (m.group(2) if m else p.stderr.strip())[:500]}
        # como o PostgREST: o HINT (código estável DFP_…) e o DETAIL da exceção vão em "hint" e "details" (v2.14.2)
        h = re.search(r'^HINT:\s+(.*)$', p.stderr, re.M)
        dt = re.search(r'^DETAIL:\s+(.*)$', p.stderr, re.M)
        err['hint'] = h.group(1).strip() if h else None
        err['details'] = dt.group(1).strip() if dt else None
        return None, err
    out = p.stdout.strip().splitlines()
    return (out[-1] if out else ''), None


FUNCS = {}


def carregar_funcoes():
    # v2.14: funções SOBRECARREGADAS (ex.: dfp_contencioso_decidir com 3 e com 5 argumentos) — guarda todas as versões e escolhe,
    # como o PostgREST, a que casa com os nomes dos argumentos enviados
    out, err = run_sql("""select coalesce(jsonb_agg(jsonb_build_object('nome', p.proname,
        'nomes', p.proargnames, 'tipos', (select jsonb_agg(format_type(t, null) order by o) from unnest(p.proargtypes) with ordinality u(t, o)),
        'padroes', p.pronargdefaults, 'ret', format_type(p.prorettype, null))), '[]')
      from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'dfp\\_%' or p.proname in
        ('get_my_entitlements', 'plataforma_municipios', 'plataforma_modulos', 'is_platform_admin', 'get_my_tenant_id', 'get_my_role',
         'is_sandbox_user', 'is_tenant_active', 'tenant_has_feature', 'current_tenant_has_feature'))""", role=None)
    if err:
        raise SystemExit(err)
    for f in json.loads(out):
        FUNCS.setdefault(f['nome'], []).append(f)


def escolher(fn, args):
    """versão da função cujos argumentos obrigatórios foram todos enviados e que conhece todos os enviados (a menor que servir)"""
    chaves = set((args or {}).keys())
    boas = []
    for f in FUNCS.get(fn, []):
        nomes = f['nomes'] or []
        obrig = set(nomes[:len(nomes) - int(f.get('padroes') or 0)])
        if chaves <= set(nomes) and obrig <= chaves:
            boas.append(f)
    return min(boas, key=lambda f: len(f['nomes'] or [])) if boas else None


def literal(v, tipo):
    if v is None:
        return f'NULL::{tipo}'
    if tipo == 'jsonb':
        return f'{q(json.dumps(v, ensure_ascii=False))}::jsonb'
    if isinstance(v, bool):
        return 'true' if v else 'false'
    if isinstance(v, list) and tipo.endswith('[]'):
        return f"array[{', '.join(q(str(x)) for x in v)}]::{tipo}"
    return f'{q(str(v))}::{tipo}'


def rpc(fn, args, sub, role=None):
    if fn not in FUNCS:
        return None, {'code': 'PGRST202', 'message': f'Could not find the function public.{fn}'}
    f = escolher(fn, args)
    if not f:
        return None, {'code': 'PGRST202', 'message': f'Could not find the function public.{fn}({", ".join(sorted((args or {}).keys()))})'}
    nomes, tipos = f['nomes'] or [], f['tipos'] or []
    partes = []
    for k, v in (args or {}).items():
        partes.append(f'{k} => {literal(v, tipos[nomes.index(k)])}')
    chamada = f"public.{fn}({', '.join(partes)})"
    sql = f'select {chamada}' if f['ret'] == 'void' else f'select coalesce(to_jsonb({chamada}), \'null\'::jsonb)'
    out, err = run_sql(sql, sub, role or ('authenticated' if sub else 'anon'))
    CHAMADAS.append({'rpc': fn, 'args': args, 'erro': err})
    if err:
        return None, err
    return (None if f['ret'] == 'void' else json.loads(out)), None


def cond_or(expr, pre=''):
    """or('a.not.is.null,b.eq.x') do postgrest-js: só is (null/true/false), eq e neq, com ou sem not"""
    partes = []
    for p in str(expr).split(','):
        m = re.match(r'^([a-z_][a-z0-9_]*)\.(not\.)?(is|eq|neq)\.(.*)$', p.strip())
        if not m:
            raise ValueError('filtro or inválido')
        col, neg, op, val = m.groups()
        if op == 'is':
            if val not in ('null', 'true', 'false'):
                raise ValueError('filtro or inválido')
            c = f'{pre}{col} is {val}'
        else:
            c = f"{pre}{col} {'=' if op == 'eq' else '<>'} {q(val)}"
        partes.append(f'not ({c})' if neg else c)
    return '(' + ' or '.join(partes) + ')'


def where(filters, pre=''):
    conds = []
    for col, op, val in filters or []:
        if op == 'or':
            conds.append(cond_or(val, pre))
            continue
        if not IDENT.match(col) or op not in ('=', '<>', '>=', '<=', 'ilike', 'in', 'is'):
            raise ValueError('filtro inválido')
        if op == 'in':
            conds.append(f"{pre}{col} in ({', '.join(q(v) for v in val) or 'null'})")
            continue
        if op == 'is':
            conds.append(f"{pre}{col} is {'null' if val is None else ('true' if val else 'false')}")
            continue
        conds.append(f'{pre}{col} {op} {q(val)}' if not isinstance(val, bool) else f'{pre}{col} {op} {"true" if val else "false"}')
    return (' where ' + ' and '.join(conds)) if conds else ''


def table(qd, sub):
    t = qd['table']
    if not IDENT.match(t):
        return None, {'message': 'tabela inválida'}
    role = 'authenticated' if sub else 'anon'
    op = qd.get('op', 'select')
    cols = qd.get('columns') or '*'
    if cols != '*' and not all(IDENT.match(c.strip()) for c in cols.split(',')):
        return None, {'message': 'colunas inválidas'}
    ret = f" returning {cols}" if qd.get('returning') else ''
    if op == 'select':
        if qd.get('head'):
            sql = f"select jsonb_build_object('count', count(*)) from public.{t}{where(qd.get('filters'))}"
        else:
            order = ''
            if qd.get('order'):
                c, asc = qd['order']
                order = f" order by {c} {'asc' if asc else 'desc'}" if IDENT.match(c) else ''
            lim = ''
            if qd.get('range'):
                a, z = qd['range']
                lim = f' limit {int(z) - int(a) + 1} offset {int(a)}'
            elif qd.get('limit'):
                lim = f" limit {int(qd['limit'])}"
            sql = f"select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from (select {cols} from public.{t}{where(qd.get('filters'))}{order}{lim}) x"
    elif op in ('insert', 'upsert'):
        rows = qd['values'] if isinstance(qd['values'], list) else [qd['values']]
        keys = [k for k in rows[0].keys() if IDENT.match(k)]
        sel = ', '.join(f'r.{k}' for k in keys)
        conflito = ''
        if op == 'upsert':
            alvo = [c.strip() for c in (qd.get('onConflict') or 'id').split(',')]
            if not all(IDENT.match(c) for c in alvo):
                return None, {'message': 'onConflict inválido'}
            conflito = (f" on conflict ({', '.join(alvo)}) do update set "
                        + ', '.join(f'{k} = excluded.{k}' for k in keys if k not in alvo))
        sql = (f"with i as (insert into public.{t} ({', '.join(keys)}) select {sel} from jsonb_populate_recordset(null::public.{t}, "
               f"{q(json.dumps(rows, ensure_ascii=False))}::jsonb) r{conflito}{' returning *' if ret else ''}) "
               + ("select coalesce(jsonb_agg(to_jsonb(i)), '[]'::jsonb) from i" if ret else "select '[]'::jsonb"))
    elif op == 'update':
        keys = [k for k in qd['values'].keys() if IDENT.match(k)]
        sets = ', '.join(f'{k} = r.{k}' for k in keys)
        w = where(qd.get('filters'), 'tt.').replace(' where ', ' and ', 1) if qd.get('filters') else ''  # tt.: evita ambiguidade com r
        sql = (f"with u as (update public.{t} as tt set {sets} from jsonb_populate_record(null::public.{t}, "
               f"{q(json.dumps(qd['values'], ensure_ascii=False))}::jsonb) r where true{w} returning tt.*) "
               "select coalesce(jsonb_agg(to_jsonb(u)), '[]'::jsonb) from u")
    elif op == 'delete':
        sql = f"with d as (delete from public.{t}{where(qd.get('filters'))} returning 1) select '[]'::jsonb"
    else:
        return None, {'message': 'operação inválida'}
    out, err = run_sql(sql, sub, role)
    CHAMADAS.append({'tabela': t, 'op': op, 'erro': err})
    if err:
        return None, err
    data = json.loads(out) if out else []
    if qd.get('head'):
        return {'count': data['count'], 'data': None}, None
    if qd.get('single'):
        if not data:
            return (None, None) if qd['single'] == 'maybe' else (None, {'message': 'nenhuma linha'})
        data = data[0]
    return data, None


# ---------------------------------------------------------------------------------------------------------------
# Edge Functions SIMULADAS (sem rede) — mesmas RPCs de serviço que as funções reais chamam (service_role).
# Os PDFs são mínimos e determinísticos; a assinatura gov.br/ICP do Termo é simulada (o teste de verdade da
# assinatura está em tests/assinatura). Só para os testes automatizados locais.
# ---------------------------------------------------------------------------------------------------------------
import base64
import hashlib
import unicodedata


def sha(v):
    return hashlib.sha256(v if isinstance(v, bytes) else str(v).encode()).hexdigest()


def sha_b64(c):
    """SHA-256 do conteúdo base64 guardado no Storage simulado (função de módulo: do_POST tem nomes locais 'sha'/'base64')"""
    return hashlib.sha256(base64.b64decode(c)).hexdigest()


def srv(fn, args):
    data, err = rpc(fn, args, None, 'service_role')
    if err:
        return {'status': 'erro', 'erro': err.get('message', '')}
    return data


def linha_sql(q_sql):
    out, _ = run_sql(q_sql, role=None)
    return out


def nome_norm(v):
    v = unicodedata.normalize('NFKD', str(v or '')).encode('ascii', 'ignore').decode().upper()
    return ' '.join(v.split())


def pdf_minimo(texto):
    return ('%PDF-1.4\n% ' + texto + '\n%%EOF\n').encode()


def gravar_storage_edge(path):
    """Como a Edge real (service_role): grava o arquivo no Storage ANTES de registrá-lo no banco (sem dono de usuário)."""
    run_sql(f"insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', {q(path)}, null) on conflict do nothing", role=None)
    CHAMADAS.append({'upload_edge': path})


def qsa_conferir(tenant, cnpj, nome, cpf):
    """QSA de demonstração (como _shared/qsa.ts): CONFERE só se nome e CPF baterem e a qualificação for de administração."""
    qd = srv('dfp_srv_qsa_demo', {'p_tenant': tenant, 'p_cnpj': cnpj}) or {}
    cpf = re.sub(r'\D', '', str(cpf or ''))
    achou = next((x for x in qd.get('socios') or [] if nome_norm(x.get('nome')) == nome_norm(nome)
                  and re.sub(r'\D', '', x.get('cpf_mascarado', '')) == cpf[3:9] and 'ADMINISTRADOR' in nome_norm(x.get('qualificacao'))), None)
    if not qd.get('demonstracao'):
        res, qual = 'NAO_CONFERIDO', None   # fora da demonstração a função real consulta a rede; no teste, sem rede
    else:
        res, qual = ('CONFERE', achou.get('qualificacao')) if achou else ('NAO_CONFERE', None)
    return {'resultado': res, 'fonte': 'QSA de demonstração (teste)', 'consultado_em': '2026-11-30T10:00:00Z',
            'sha256_resposta': sha(json.dumps(qd, sort_keys=True)), 'nome_informado': nome, 'qualificacao': qual}


def gerar_comprovante(numero, codigo, municipio):
    d = srv('dfp_srv_comprovante_dados', {'p_numero': numero, 'p_codigo': codigo, 'p_municipio': municipio or None})
    if not d or d.get('status') == 'nao_confere':
        return {'status': 'nao_confere'}
    if d.get('status') != 'ok':
        return {'status': 'sem_ciencia', 'entrega_situacao': d.get('entrega_situacao')}
    # F9 (como _shared/comprovante_obter.ts): só há comprovante de ciência VIGENTE e do registro atual do ato —
    # renovação aberta, ato cancelado/retificado ou ciência substituída → 'sem_ciencia', mesmo com PDF já gravado
    row = linha_sql(f"select coalesce(entrega_situacao, '') || '|' || coalesce(status_doc, '') || '|' || (ciencia_em is not null)::text || '|' "
                    f"|| coalesce(ciencia_registro_id::text, '') from public.dfp_documentos where id = {q(d['documento_id'])}")
    if not row:
        return {'status': 'sem_ciencia', 'entrega_situacao': None}
    sit, status_doc, tem_ciencia, reg = row.split('|')
    CHAMADAS.append({'edge': 'comprovante_vigencia', 'situacao': sit, 'status_doc': status_doc})
    if sit != 'CIENTE' or tem_ciencia != 'true' or status_doc in ('CANCELADO', 'RETIFICADO') or reg != str(d.get('ciencia_id') or ''):
        return {'status': 'sem_ciencia', 'entrega_situacao': sit or None}
    c = d.get('ciencia') or {}
    pdf = pdf_minimo(f"COMPROVANTE DE CIENCIA E ENTREGA {d['numero_comprovante']} meio {c.get('meio')} nivel {c.get('nivel')} "
                     f"minimo {c.get('nivel_minimo')} hash {c.get('hash')}{' DEMONSTRACAO - dados ficticios' if d.get('demonstracao') else ''}")
    s = sha(pdf)
    caminho = f"{d['tenant_id']}/ciencia/{d['documento_id']}_comprovante_{s[:16]}.pdf"
    if not d.get('existente'):
        gravar_storage_edge(caminho)
    reg = srv('dfp_srv_comprovante_registrar', {'p_ciencia_id': d['ciencia_id'], 'p_path': caminho, 'p_sha256': s, 'p_modelo': 'CC_V1'})
    if not reg or reg.get('status') == 'erro':
        return {'status': 'erro'}
    return {'status': 'ok', 'numero': reg['numero'], 'sha256': reg['sha256'], 'pdf_base64': base64.b64encode(pdf).decode()}


def edge_confirmar(body, ua):
    tok = str(body.get('token') or '')
    if not re.fullmatch(r'[A-Za-z0-9_-]{16,128}', tok):
        return {'status': 'invalido'}
    h = sha(tok)
    acao = str(body.get('acao') or 'consultar')
    CHAMADAS.append({'edge': 'confirmar-recebimento', 'acao': acao, 'sessao_servidor': bool(body.get('sessao_servidor')),
                     'install': bool(body.get('install_id'))})
    nonce = str(body.get('nonce') or '')
    base = {'nonce_sha256': sha(nonce) if nonce else '', 'ip': '10.9.8.7', 'user_agent': ua}
    if acao == 'consultar':
        return srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'consultar', 'p_dados': {}})
    if acao == 'acessar_pdf':
        r = srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'acessar_pdf', 'p_dados': base})
        if r.get('status') == 'ok':
            r['pdf_base64'] = base64.b64encode(pdf_minimo(f"DOCUMENTO OFICIAL {r.get('numero')} {r.get('pdf_sha256')}")).decode()
        return r
    ident = body.get('identificacao') or {}
    dados = {**ident, **base, 'sessao_servidor': bool(body.get('sessao_servidor'))}
    if body.get('install_id'):
        dados['install_sha256'] = sha(body['install_id'])
    td = srv('dfp_srv_token_ciencia_dados', {'p_token_sha256': h}) or {}
    remoto_pj = td.get('canal') in ('EMAIL', 'WHATSAPP') and td.get('natureza') == 'PJ'
    if acao == 'confirmar' and remoto_pj and str(ident.get('qualidade', '')).upper() == 'REPRESENTANTE_LEGAL':
        # contrato r2: a Edge confere o QSA, grava a prova (dfp_srv_recebedor_prova_token) e manda só o id; p_dados.qsa não vale mais
        res_q = qsa_conferir(td.get('tenant_id'), td.get('cnpj'), ident.get('nome'), ident.get('cpf'))
        prova, err = rpc('dfp_srv_recebedor_prova_token', {'p_token_sha256': h, 'p_cpf': re.sub(r'\D', '', str(ident.get('cpf') or '')), 'p_resultado': res_q},
                         None, 'service_role')
        CHAMADAS.append({'edge': 'confirmar-recebimento', 'acao': 'qsa_prova_token', 'resultado': res_q['resultado'], 'erro': err})
        if prova:
            dados['qsa_prova_id'] = prova
    if acao == 'confirmar':
        return srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'confirmar', 'p_dados': dados})
    if acao == 'termo':
        r = srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'preparar_termo', 'p_dados': dados})
        if r.get('status') != 'ok':
            return r
        t = r.get('termo') or {}
        pdf = pdf_minimo(f"TERMO DE CIENCIA {t.get('numero')} {t.get('codigo')} {t.get('pdf_sha256')} {t.get('cpf_mascarado')} fuso {t.get('fuso')}")
        s_ = sha(pdf)
        # contrato r2: o termo base é gravado no Storage (com o id do documento no nome) ANTES do registro, com o nonce do acessar_pdf
        caminho = f"{td['tenant_id']}/ciencia/{td['documento_id']}_termo_base_{s_[:16]}.pdf"
        gravar_storage_edge(caminho)
        g = srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'termo_gerado',
                                               'p_dados': {'path': caminho, 'sha256': s_, 'nonce_sha256': base['nonce_sha256']}})
        if (g or {}).get('status') != 'ok':
            return {'status': (g or {}).get('status', 'erro')}
        return {**{k: v for k, v in r.items() if k != 'termo'}, 'status': 'ok', 'termo_gerado': True, 'sha256': s_, 'termo_sha256': s_,
                'fuso': r.get('fuso') or t.get('fuso') or 'America/Sao_Paulo',
                'pdf_base64': base64.b64encode(pdf).decode()}
    if acao == 'enviar_assinado':
        try:
            pdf = base64.b64decode(body.get('pdf_base64') or '')
        except Exception:
            return {'status': 'assinatura_recusada', 'motivos': ['arquivo inválido']}
        m = re.search(rb'CPF=(\d{11})', pdf)
        # simulação: o "termo original" é o arquivo sem o sufixo da assinatura simulada (a Edge real extrai a revisão assinada do PDF)
        original = pdf.split(b'% assinado', 1)[0]
        caminho = f"{td.get('tenant_id')}/ciencia/{td.get('documento_id')}_termo_assinado_{sha(pdf)[:16]}.pdf"
        gravar_storage_edge(caminho)   # contrato r2: o assinado é gravado antes do registro
        cpf_cert = m.group(1).decode() if m else ''
        dados_a = {'path': caminho, 'sha256': sha(pdf), 'termo_original_sha256': sha(original) if original != pdf else '',
                   'nivel': 'Q3' if b'ICP-BRASIL' in pdf else 'A2', 'status': 'VALIDA_SEM_CADEIA' if td.get('demonstracao') else 'VALIDA',
                   'cpf_certificado': cpf_cert, 'assinante': 'ASSINANTE SIMULADO', 'emissor': 'AC Final do Governo Federal do Brasil v1 (simulada)',
                   **base}
        ident_t = td.get('identificacao') or {}
        if remoto_pj and str(ident_t.get('qualidade', '')).upper() == 'REPRESENTANTE_LEGAL' and cpf_cert:
            # PJ remota sem e-CNPJ: prova do QSA ligada ao CPF DO CERTIFICADO (gravada pela Edge; o banco ignora p_dados.qsa)
            res_q = qsa_conferir(td.get('tenant_id'), td.get('cnpj'), ident_t.get('nome'), cpf_cert)
            prova, _ = rpc('dfp_srv_recebedor_prova_token', {'p_token_sha256': h, 'p_cpf': cpf_cert, 'p_resultado': res_q}, None, 'service_role')
            if prova:
                dados_a['qsa_prova_id'] = prova
        return srv('dfp_srv_ciencia_assinada', {'p_token_sha256': h, 'p_dados': dados_a})
    if acao == 'comprovante':
        if not td.get('documento_id'):
            return {'status': 'invalido'}
        # como a Edge real: só com o link já confirmado (ou ciência por outro meio); senão 'sem_ciencia'
        info = srv('dfp_srv_ciencia_eletronica', {'p_token_sha256': h, 'p_acao': 'consultar', 'p_dados': {}}) or {}
        if info.get('canal') == 'TEOR' or info.get('status') not in ('ja_confirmado', 'ciencia_por_outro_meio'):
            return {**info, 'status': 'sem_ciencia' if info.get('status') == 'pendente' else info.get('status')}
        row = linha_sql(f"select numero_doc || '|' || codigo_verificacao || '|' || tenant_id from public.dfp_documentos where id = {q(td['documento_id'])}")
        numero, codigo, ten = row.split('|')
        return gerar_comprovante(numero, codigo, ten)
    return {'status': 'acao_invalida'}


def edge_conferir_qsa(body):
    sub = body.get('sub')
    if not sub:
        return 401, {'error': 'Sessão de usuário obrigatória.'}
    doc = str(body.get('documento_id') or '')
    row = linha_sql(f"select tenant_id || '|' || coalesce(cnpj, '') from public.dfp_documentos where id = {q(doc)}")
    if not row:
        return 404, {'error': 'documento não encontrado'}
    ten, cnpj = row.split('|', 1)
    if len(re.sub(r'[^0-9A-Za-z]', '', cnpj)) != 14:
        return 422, {'error': 'o ato não é de pessoa jurídica com CNPJ'}
    cpf = re.sub(r'\D', '', str(body.get('cpf') or ''))
    res_q = qsa_conferir(ten, cnpj, body.get('nome'), cpf)
    res = res_q['resultado']
    prova, err = rpc('dfp_srv_recebedor_prova', {'p_auth_uid': sub, 'p_documento_id': doc, 'p_tipo': 'QSA_DADOS_ABERTOS', 'p_cpf': cpf,
                                                 'p_resultado': res_q}, None, 'service_role')
    CHAMADAS.append({'edge': 'conferir-qsa', 'resultado': res, 'erro': err})
    if err:
        return 422, {'error': err.get('message', '')}
    return 200, {'resultado': res, 'prova_id': prova, 'fonte': 'dados abertos do CNPJ — diligência, não certidão'}


def edge_verificar_assinatura(body, tok):
    """Como a Edge 'verificar-assinatura' (a criptografia de verdade é testada em tests/assinatura): exige a sessão do usuário,
    baixa do Storage o PDF enviado e o emitido, confere se há assinatura (/ByteRange) e se o arquivo contém o emitido byte a byte,
    registra pela RPC de serviço e, se recusar, apaga o arquivo enviado."""
    sub = tok.split('.', 1)[1] if tok.startswith('teste.') else None
    if not sub:
        return 401, {'ok': False, 'error': 'Sessão de usuário obrigatória.'}
    doc_id, caminho = str(body.get('documento_id') or ''), str(body.get('path') or '')
    linha = linha_sql(f"select d.pdf_path || '|' || coalesce(d.pdf_assinado_path, '') || '|' || coalesce(d.numero_doc, '') from public.dfp_documentos d "
                      f"join public.dfp_servidores s on s.auth_user_id = {q(sub)}::uuid and s.tenant_id = d.tenant_id where d.id = {q(doc_id)}")
    if not linha:
        return 404, {'ok': False, 'error': 'Documento não encontrado.'}
    pdf_path, ja, numero = linha.split('|', 2)
    # como caminhoAssinadoValido (v2.11.1): nome EXATO do PDF assinado deste documento (número + id), nunca o original emitido
    if not numero or '_' in numero or '..' in caminho or not re.fullmatch(
            r'niteroi-rj/[0-9A-Za-z-]{1,20}/' + re.escape(numero) + '_' + re.escape(doc_id) + r'_assinado_govbr(_[0-9a-z]{1,16})?\.pdf', caminho):
        return 400, {'ok': False, 'error': 'Documento ou caminho inválido.'}
    if ja:
        return 409, {'ok': False, 'error': 'Este documento já tem versão assinada registrada (gravação única).'}
    c = CONTEUDO.get(('dfp-documentos', caminho))
    if c is None:
        return 404, {'ok': False, 'error': 'Arquivo não encontrado no armazenamento.'}
    assinado = base64.b64decode(c)
    orig = CONTEUDO.get(('dfp-documentos', pdf_path))
    original = base64.b64decode(orig) if orig else None
    motivos = []
    if b'/ByteRange' not in assinado:
        status = 'SEM_ASSINATURA'; motivos.append('O arquivo não tem assinatura digital.')
    elif original is None or not assinado.startswith(original):
        status = 'INVALIDA'; motivos.append('O PDF assinado não contém exatamente o documento oficial emitido.')
    else:
        status = 'VALIDA_SEM_CADEIA'; motivos.append('Raízes de confiança não configuradas: a cadeia do certificado não foi conferida.')
    quando = '2026-11-30T15:00:00Z'
    reg, err = rpc('dfp_srv_registrar_assinatura', {
        'p_auth_uid': sub, 'p_documento_id': doc_id, 'p_pdf_path': caminho, 'p_hash_sha256': hashlib.sha256(assinado).hexdigest(),
        'p_status': status, 'p_resultado': {'status': status, 'assinaturas': [{'assinante': {'nome': 'FISCAL E2E', 'emissor': 'AC TESTE E2E'}}]},
        'p_assinante': 'FISCAL E2E', 'p_data_assinatura': quando, 'p_nivel': 'Q3'}, None, 'service_role')
    if err:
        return 400, {'ok': False, 'error': str(err.get('message', '')).replace('DFP: ', '')}
    aceito = bool(reg and reg.get('aceito'))
    if not aceito:
        CONTEUDO.pop(('dfp-documentos', caminho), None)
        run_sql(f"delete from storage.objects where bucket_id = 'dfp-documentos' and name = {q(caminho)}", role=None)
    CHAMADAS.append({'funcao': 'verificar-assinatura', 'path': caminho, 'status': status, 'aceito': aceito, 'token_publico': False})
    return 200, {'ok': True, 'aceito': aceito, 'status': status, 'motivos': motivos, 'assinante': 'FISCAL E2E', 'emissor': 'AC TESTE E2E',
                 'data_assinatura': quando, 'cadeia_conferida': False, 'nivel': 'Q3'}


def edge_email_doc(body, tok):
    sub = body.get('sub') or (tok.split('.', 1)[1] if tok.startswith('teste.') else None)   # sessão do usuário (como o JWT real)
    if not sub or tok.startswith('sb_publishable_'):
        return 401, {'ok': False, 'error': 'Sessão de usuário obrigatória.'}
    origem = body.get('origem_canal')
    if not isinstance(origem, dict) or not origem.get('origem'):
        return 400, {'ok': False, 'error': 'informe a origem do e-mail (de onde veio o endereço)'}
    serv = linha_sql(f"select id from public.dfp_servidores where auth_user_id = {q(sub)}::uuid")
    # contrato r2: a checagem recebe o servidor (p_por) e roda as mesmas condições da entrega ANTES de qualquer envio
    _, err = rpc('dfp_srv_email_destino_checar', {'p_documento_id': body.get('documento_id'), 'p_destino': body.get('para'), 'p_origem': origem,
                                                  'p_por': serv or None}, None, 'service_role')
    CHAMADAS.append({'edge': 'ler-documento', 'acao': 'email_destino_checar', 'p_por': bool(serv), 'erro': err})
    if err:
        return 422, {'ok': False, 'error': re.sub(r'^DFP:\s*', '', err.get('message', ''))}
    token = secrets.token_urlsafe(32)
    r, err = rpc('dfp_srv_entrega_email', {'p_documento_id': body.get('documento_id'), 'p_comunicacao_id': None, 'p_token_sha256': sha(token),
                                           'p_destino': body.get('para'), 'p_origem': origem, 'p_por': serv}, None, 'service_role')
    if err:
        return 422, {'ok': False, 'error': re.sub(r'^DFP:\s*', '', err.get('message', ''))}
    return 200, {'ok': True, 'data': {'sandbox': True, 'sent': False, 'nivel_exigido': r.get('nivel_exigido'),
                                      'link_confirmacao_teste': f"http://127.0.0.1:{os.environ.get('DFP_E2E_PORTA_APP', '8765')}/index.html?confirmar={token}"}}


def gravar_resumo_senha(email, senha):
    """como o GoTrue: guarda o resumo bcrypt da senha de login em auth.users.encrypted_password (a Fase 0.6 confere a senha de login
    no banco para criar/trocar a senha de assinatura — sem o resumo bcrypt a conta é "sem senha de login")"""
    run_sql(f"update auth.users set encrypted_password = extensions.crypt({q(senha)}, extensions.gen_salt('bf', 4)) where lower(email) = lower({q(email)})",
            role=None)


def auth_user_id(email):
    out, _ = run_sql(f"select coalesce((select id::text from auth.users where lower(email) = lower({q(email)})), '')", role=None)
    return out or None


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _cors(self):
        self.send_header('Access-Control-Allow-Origin', '*')
        self.send_header('Access-Control-Allow-Headers', 'content-type, apikey, authorization')
        self.send_header('Access-Control-Allow-Methods', 'POST, GET, OPTIONS')

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.end_headers()

    def _json(self, code, obj):
        b = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self._cors()
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path == '/__chamadas':
            return self._json(200, CHAMADAS)
        self._json(404, {})

    def do_POST(self):
        n = int(self.headers.get('content-length') or 0)
        body = json.loads(self.rfile.read(n) or b'{}')
        sub = body.get('sub')
        p = self.path
        try:
            if p.startswith('/rpc/'):
                data, err = rpc(p[5:], body.get('args'), sub)
                return self._json(200, {'data': data, 'error': err})
            if p == '/table':
                data, err = table(body['q'], sub)
                if isinstance(data, dict) and 'count' in data and data.get('data') is None and body['q'].get('head'):
                    return self._json(200, {'data': None, 'count': data['count'], 'error': err})
                return self._json(200, {'data': data, 'error': err})
            if p == '/storage/upload':
                if not sub:
                    return self._json(200, {'error': {'message': 'not authenticated'}})
                _, err = run_sql(f"insert into storage.objects (bucket_id, name, owner_id) values ({q(body['bucket'])}, {q(body['path'])}, auth.uid()::text)", sub)
                if err and err.get('code') == '23505':
                    err = {'message': 'The resource already exists', 'statusCode': '409'}
                if not err and body.get('conteudo'):
                    CONTEUDO[(body['bucket'], body['path'])] = body['conteudo']   # gravação única: o 1º conteúdo fica
                CHAMADAS.append({'upload': body['path'], 'erro': err,
                                 'sha256': sha_b64(body['conteudo']) if body.get('conteudo') else None})
                return self._json(200, {'data': None if err else {'path': body['path']}, 'error': err})
            if p == '/storage/download':
                if not sub:
                    return self._json(200, {'error': {'message': 'not authenticated'}})
                # a RLS de leitura do Storage (dono, chefia ou quem enxerga o documento) decide se o usuário vê o objeto
                vis, err = run_sql(f"select count(*) from storage.objects where bucket_id = {q(body['bucket'])} and name = {q(body['path'])}", sub)
                c = CONTEUDO.get((body['bucket'], body['path']))
                if err or vis != '1' or c is None:
                    return self._json(200, {'error': {'message': 'Object not found', 'statusCode': '404'}})
                return self._json(200, {'conteudo': c})
            if p == '/__storage_semear':
                # só para os testes: coloca um arquivo no Storage simulado (como se a emissão o tivesse gravado)
                run_sql(f"insert into storage.objects (bucket_id, name, owner_id) values ({q(body['bucket'])}, {q(body['path'])}, null) on conflict do nothing", role=None)
                CONTEUDO[(body['bucket'], body['path'])] = body['conteudo']
                return self._json(200, {'ok': True})
            if p == '/__storage':
                c = CONTEUDO.get((body.get('bucket') or 'dfp-documentos', body.get('path')))
                return self._json(200, {'sha256': sha_b64(c) if c else None})
            if p == '/auth/password':
                uid = auth_user_id(body['email'])
                if not uid or SENHAS.get(body['email'].lower()) != body['password']:
                    return self._json(200, {'error': {'message': 'Invalid login credentials'}})
                meta, _ = run_sql(f"select coalesce(raw_user_meta_data, '{{}}'::jsonb)::text from auth.users where id = {q(uid)}::uuid", role=None)
                return self._json(200, {'session': {'access_token': f'teste.{uid}', 'user': {'id': uid, 'email': body['email'], 'user_metadata': json.loads(meta or '{}')}}})
            if p == '/auth/logout':
                # revisão de segurança 2.14.1 (A1): o /logout do Auth (revoga a sessão do token no servidor) — registrado para o teste
                tok = (self.headers.get('authorization') or '').replace('Bearer ', '') or str(body.get('token') or '')
                CHAMADAS.append({'logout': tok, 'scope': body.get('scope') or 'global'})
                return self._json(200, {})
            if p == '/auth/otp':
                email = body['email'].lower()
                if not auth_user_id(email):
                    _, err = run_sql(f"insert into auth.users (email) values ({q(email)})", role=None)
                    if err:
                        return self._json(200, {'error': {'message': 'Database error saving new user'}})
                OTP_PENDENTE[email] = '123456'
                return self._json(200, {})
            if p == '/auth/verify':
                email = body['email'].lower()
                if OTP_PENDENTE.get(email) != body.get('token'):
                    return self._json(200, {'error': {'message': 'Token has expired or is invalid'}})
                return self._json(200, {'session': {'access_token': f'teste.{auth_user_id(email)}', 'user': {'id': auth_user_id(email), 'email': email}}})
            if p == '/auth/update':
                out, _ = run_sql(f"select email from auth.users where id = {q(sub)}::uuid", role=None)
                if body.get('password'):
                    SENHAS[out.lower()] = body['password']
                    gravar_resumo_senha(out, body['password'])
                if isinstance(body.get('data'), dict):
                    run_sql(f"update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data, '{{}}'::jsonb) || {q(json.dumps(body['data']))}::jsonb where id = {q(sub)}::uuid", role=None)
                return self._json(200, {})
            if p == '/__senha':
                SENHAS[body['email'].lower()] = body['password']
                gravar_resumo_senha(body['email'], body['password'])
                return self._json(200, {})
            if p == '/functions/v1/confirmar-recebimento':
                # página pública (sem login): como a Edge Function real, só fala com o banco pelas RPCs de serviço
                return self._json(200, edge_confirmar(body, self.headers.get('user-agent') or ''))
            if p == '/functions/v1/verificar-assinatura':
                code, obj = edge_verificar_assinatura(body, (self.headers.get('authorization') or '').replace('Bearer ', ''))
                return self._json(code, obj)
            if p == '/functions/v1/conferir-qsa':
                code, obj = edge_conferir_qsa(body)
                return self._json(code, obj)
            if p == '/functions/v1/ler-documento' and body.get('action') == 'enviar_email_doc':
                tok = (self.headers.get('authorization') or '').replace('Bearer ', '')
                CHAMADAS.append({'funcao': 'ler-documento', 'token_publico': tok.startswith('sb_publishable_') or tok == '', 'acao': 'enviar_email_doc'})
                code, obj = edge_email_doc(body, tok)
                return self._json(code, obj)
            if p == '/functions/v1/validar-documento' and body.get('acao') == 'comprovante':
                CHAMADAS.append({'edge': 'validar-documento', 'acao': 'comprovante'})
                return self._json(200, gerar_comprovante(str(body.get('numero') or '').upper(), re.sub(r'[^A-Za-z0-9]', '', str(body.get('codigo') or '')).upper(),
                                                         body.get('municipio') or None))
            if p == '/functions/v1/validar-documento':
                # como a Edge Function real: chama como service_role (o anônimo não acessa a função)
                data, err = rpc('dfp_validar_documento', {'p_numero': body.get('numero'), 'p_codigo': body.get('codigo'), 'p_ip': '127.0.0.1',
                                                          'p_municipio': body.get('municipio') or None}, None, 'service_role')
                return self._json(200, data if not err else {'status': 'erro', 'err': err})
            if p == '/functions/v1/ferias' and body.get('action') == 'emitir_ci':
                # como a Edge Function real (o PDF de verdade é testado em tests/ferias/ci_pdf_test.ts): confere a sessão,
                # lê a CI como service_role, registra o PDF e o e-mail SIMULADO
                tok = (self.headers.get('authorization') or '').replace('Bearer ', '')
                if tok.startswith('sb_publishable_') or not tok:
                    return self._json(401, {'ok': False, 'error': 'Sessão de usuário obrigatória.'})
                ci, err = rpc('dfp_srv_ferias_ci', {'p_id': body.get('pedido_id')}, None, 'service_role')
                if err or not ci or ci.get('status') != 'APROVADA':
                    return self._json(409, {'ok': False, 'error': 'A CI só é emitida depois da confirmação da chefia.'})
                import base64, hashlib
                pdf = f"%PDF-1.4 CI {ci['ci_numero']} {ci['solicitante']['hash']} {ci['aprovador']['hash']}".encode()
                sha = hashlib.sha256(pdf).hexdigest()
                if not ci.get('ci_pdf_path'):
                    rpc('dfp_srv_ferias_ci_pdf', {'p_id': ci['id'], 'p_path': f"{ci['tenant_id']}/ci/{ci['ci_numero']}.pdf", 'p_sha256': sha}, None, 'service_role')
                    if ci.get('notificacao_id'):
                        rpc('dfp_srv_notificacao_email', {'p_id': ci['notificacao_id'], 'p_status': 'SIMULADO'}, None, 'service_role')
                CHAMADAS.append({'funcao': 'ferias', 'acao': 'emitir_ci', 'token_publico': False})
                return self._json(200, {'ok': True, 'data': {'pdf_base64': base64.b64encode(pdf).decode(), 'sha256': sha, 'email': 'SIMULADO'}})
            if p.startswith('/functions/v1/'):
                # registra QUEM chamou: a função exige a sessão do usuário (JWT), nunca a chave pública
                tok = (self.headers.get('authorization') or '').replace('Bearer ', '')
                CHAMADAS.append({'funcao': p.rsplit('/', 1)[-1], 'token_publico': tok.startswith('sb_publishable_') or tok == '', 'acao': body.get('action')})
                return self._json(503, {'ok': False, 'error': 'IA indisponível no ambiente de teste'})
            return self._json(404, {'error': {'message': 'rota desconhecida'}})
        except Exception as e:  # noqa
            return self._json(500, {'error': {'message': str(e)}})


if __name__ == '__main__':
    carregar_funcoes()
    print(f'ponte de teste na porta {PORT} ({sum(len(v) for v in FUNCS.values())} funções)', flush=True)
    ThreadingHTTPServer(('127.0.0.1', PORT), H).serve_forever()
