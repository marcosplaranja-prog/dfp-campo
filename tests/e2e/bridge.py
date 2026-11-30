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
        return None, {'code': m.group(1) if m else 'XX000', 'message': (m.group(2) if m else p.stderr.strip())[:500]}
    out = p.stdout.strip().splitlines()
    return (out[-1] if out else ''), None


FUNCS = {}


def carregar_funcoes():
    out, err = run_sql("""select coalesce(jsonb_object_agg(p.proname, jsonb_build_object(
        'nomes', p.proargnames, 'tipos', (select jsonb_agg(format_type(t, null) order by o) from unnest(p.proargtypes) with ordinality u(t, o)),
        'ret', format_type(p.prorettype, null))), '{}')
      from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'dfp\\_%' or p.proname in
        ('get_my_entitlements', 'plataforma_municipios', 'plataforma_modulos', 'is_platform_admin', 'get_my_tenant_id', 'get_my_role',
         'is_sandbox_user', 'is_tenant_active', 'tenant_has_feature', 'current_tenant_has_feature'))""", role=None)
    if err:
        raise SystemExit(err)
    FUNCS.update(json.loads(out))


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
    f = FUNCS[fn]
    nomes, tipos = f['nomes'] or [], f['tipos'] or []
    partes = []
    for k, v in (args or {}).items():
        if k not in nomes:
            return None, {'code': 'PGRST202', 'message': f'Could not find the function public.{fn}({k})'}
        partes.append(f'{k} => {literal(v, tipos[nomes.index(k)])}')
    chamada = f"public.{fn}({', '.join(partes)})"
    sql = f'select {chamada}' if f['ret'] == 'void' else f'select coalesce(to_jsonb({chamada}), \'null\'::jsonb)'
    out, err = run_sql(sql, sub, role or ('authenticated' if sub else 'anon'))
    CHAMADAS.append({'rpc': fn, 'args': args, 'erro': err})
    if err:
        return None, err
    return (None if f['ret'] == 'void' else json.loads(out)), None


def where(filters, pre=''):
    conds = []
    for col, op, val in filters or []:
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
                CHAMADAS.append({'upload': body['path'], 'erro': err})
                return self._json(200, {'data': None if err else {'path': body['path']}, 'error': err})
            if p == '/auth/password':
                uid = auth_user_id(body['email'])
                if not uid or SENHAS.get(body['email'].lower()) != body['password']:
                    return self._json(200, {'error': {'message': 'Invalid login credentials'}})
                meta, _ = run_sql(f"select coalesce(raw_user_meta_data, '{{}}'::jsonb)::text from auth.users where id = {q(uid)}::uuid", role=None)
                return self._json(200, {'session': {'access_token': 'teste', 'user': {'id': uid, 'email': body['email'], 'user_metadata': json.loads(meta or '{}')}}})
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
                return self._json(200, {'session': {'access_token': 'teste', 'user': {'id': auth_user_id(email), 'email': email}}})
            if p == '/auth/update':
                out, _ = run_sql(f"select email from auth.users where id = {q(sub)}::uuid", role=None)
                if body.get('password'):
                    SENHAS[out.lower()] = body['password']
                if isinstance(body.get('data'), dict):
                    run_sql(f"update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data, '{{}}'::jsonb) || {q(json.dumps(body['data']))}::jsonb where id = {q(sub)}::uuid", role=None)
                return self._json(200, {})
            if p == '/__senha':
                SENHAS[body['email'].lower()] = body['password']
                return self._json(200, {})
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
    print(f'ponte de teste na porta {PORT} ({len(FUNCS)} funções)', flush=True)
    ThreadingHTTPServer(('127.0.0.1', PORT), H).serve_forever()
