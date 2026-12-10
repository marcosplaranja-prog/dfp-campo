#!/usr/bin/env python3
"""Sonda de isolamento entre municípios: chama TODAS as RPCs públicas executáveis por 'authenticated'
como usuário de Manaus (admin e fiscal), passando ids de objetos de Niterói em todos os argumentos de id
(e dentro do jsonb 'p'). Cada chamada roda numa subtransação desfeita (nada fica gravado).
Classifica: BLOQUEADO (erro de permissão/não encontrado), ERRO_OUTRO (erro de negócio: revisar se passou da checagem
de tenant), SUCESSO (revisar: devolveu algo ou gravou), VAZAMENTO? (resultado contém marcador de Niterói).
Uso: python3 -I sonda_isolamento.py <banco> <saida.tsv>"""
import json
import subprocess
import sys

DB = sys.argv[1]
OUT = sys.argv[2]
PSQL = ['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-d', DB, '-At', '-q', '-X', '-v', 'ON_ERROR_STOP=1']


def sql(q):
    return subprocess.run(PSQL, input=q, capture_output=True, text=True, check=True).stdout.strip()


def um(q):
    v = sql(q)
    return v.splitlines()[0] if v else None


import os
NIT = os.environ.get('SONDA_FILTRO', "tenant_id = 'niteroi-rj'")
pool = {
    'doc_auto': um(f"select id from public.dfp_documentos t where {NIT} and tipo = 'AUTO DE INFRAÇÃO' and status_doc not in ('CANCELADO','RETIFICADO') order by emitido_em desc limit 1"),
    'doc_int': um(f"select id from public.dfp_documentos t where {NIT} and tipo = 'INTIMAÇÃO' and status_doc not in ('CANCELADO','RETIFICADO') order by emitido_em desc limit 1"),
    'demanda': um(f"select id from public.dfp_demandas t where {NIT} limit 1"),
    'contencioso': um(f"select id from public.dfp_contencioso t where {NIT} limit 1"),
    'ferias': um(f"select id from public.dfp_ferias t where {NIT} limit 1"),
    'bloqueio': um(f"select id from public.dfp_ferias_bloqueios t where {NIT} limit 1"),
    'lacre': um(f"select id from public.dfp_lacres t where {NIT} limit 1"),
    'declaracao': um(f"select id from public.dfp_prod_declaracoes t where {NIT} limit 1"),
    'designacao': um(f"select id from public.dfp_prod_designacoes t where {NIT} limit 1"),
    'permissao': um(f"select id from public.dfp_prod_permissoes t where {NIT} limit 1"),
    'atividade': um(f"select id from public.dfp_atividades_externas t where {NIT} limit 1"),
    'pendencia': um(f"select id from public.dfp_integracao_pendencias t where {NIT} limit 1"),
    'mapa': um(f"select id from public.dfp_prod_mapas t where {NIT} limit 1"),
    'escala': um(f"select id from public.dfp_escalas t where {NIT} limit 1"),
    'turno': um(f"select id from public.dfp_escala_turnos t where {NIT} limit 1"),
    'alocacao': um(f"select id from public.dfp_escala_alocacoes t where {NIT} limit 1"),
    'troca': um(f"select id from public.dfp_escala_trocas t where {NIT} limit 1"),
    'entrega': um(f"select id from public.dfp_entregas t where {NIT} limit 1"),
    'envio': um(f"select id from public.dfp_portal_envios t where {NIT} limit 1"),
    'reserva': um(f"select id from public.dfp_numeracao_reservas t where {NIT} limit 1"),
    'apreensao': um(f"select id from public.dfp_apreensoes t where {NIT} limit 1"),
    'alvo': um(f"select id from public.dfp_alvos t where {NIT} limit 1"),
    'conector': um(f"select id from public.dfp_conectores t where {NIT} limit 1"),
    'lancamento': um(f"select id from public.dfp_prod_lancamentos t where {NIT} limit 1"),
    'tenant_uuid': um("select id from public.tenants where slug = 'niteroi-rj'"),
    'servidor': 'u_fa',
    'cnpj': um(f"select cnpj from public.dfp_documentos t where {NIT} and cnpj <> '' limit 1"),
    'razao': um(f"select razao_social from public.dfp_documentos t where {NIT} and razao_social <> '' limit 1"),
}
marcadores = ['niteroi-rj', 'Niterói', 'u_fa', 'u_fb', 'u_coord', 'u_dir', 'u20_'] + [v for k, v in pool.items() if k.startswith('doc_') and v]
nums = sql(f"select numero_doc from public.dfp_documentos t where {NIT}").splitlines()

funcs = json.loads(sql("""select jsonb_agg(jsonb_build_object('nome', p.proname, 'nomes', p.proargnames,
  'tipos', (select jsonb_agg(format_type(t, null) order by o) from unnest(p.proargtypes::oid[]) with ordinality u(t, o)), 'vol', p.provolatile::text))
  from pg_proc p where p.pronamespace = 'public'::regnamespace and has_function_privilege('authenticated', p.oid, 'execute')
  and p.proname not in ('is_platform_admin','get_my_tenant_id','get_my_role','is_sandbox_user','current_tenant_has_feature','get_my_entitlements')"""))


def uuid_para(fn, nome):
    m = {'p_mapa_id': 'mapa', 'p_escala': 'escala', 'p_turno': 'turno', 'p_alocacao': 'alocacao', 'p_troca': 'troca',
         'p_entrega_id': 'entrega', 'p_envio': 'envio', 'p_reserva_id': 'reserva', 'p_apreensao': 'apreensao', 'p_alvo': 'alvo',
         'p_tenant': 'tenant_uuid', 'p_consulta_id': None}
    if nome in m:
        return pool.get(m[nome]) if m[nome] else '00000000-0000-0000-0000-000000000000'
    if nome == 'p_id':
        for chave, alvo in [('contencioso', 'contencioso'), ('ferias_desbloquear', 'bloqueio'), ('ferias', 'ferias'), ('lacre', 'lacre'),
                            ('declaracao', 'declaracao'), ('designacao', 'designacao'), ('permissao', 'permissao'), ('atividade', 'atividade'),
                            ('portal_arquivo', None)]:
            if chave in fn:
                return pool.get(alvo) if alvo else '00000000-0000-0000-0000-000000000000'
    return '00000000-0000-0000-0000-000000000000'


def literal(fn, nome, tipo):
    doc = pool['doc_auto'] if any(k in fn for k in ('auto', 'contencioso', 'cobranca', 'sei', 'ecidade', 'prod')) else pool['doc_int']
    if tipo == 'uuid':
        return f"'{uuid_para(fn, nome)}'::uuid"
    if tipo == 'uuid[]':
        return f"array['{pool['mapa']}']::uuid[]"
    if tipo == 'bigint':
        if nome == 'p_lancamento_id':
            return f"{pool['lancamento']}::bigint"
        if 'pendencia' in fn:
            return f"{pool['pendencia']}::bigint"
        return '1::bigint'
    if tipo == 'bigint[]':
        return f"array[{pool['lancamento']}]::bigint[]"
    if tipo == 'text[]':
        return f"array['{pool['demanda']}']::text[]" if nome == 'p_ids' else "array['2026-09-07']::text[]"
    if tipo == 'boolean':
        return 'true'
    if tipo == 'integer':
        return {'p_qtd': '1', 'p_limite': '50', 'p_ano': '2026', 'p_max': '3', 'p_pct': '30', 'p_dias': '10', 'p_versao_esperada': 'null'}.get(nome, '1')
    if tipo == 'numeric':
        return '100'
    if tipo == 'date':
        return "current_date"
    if tipo == 'jsonb':
        j = {'id': doc, 'documento_id': doc, 'demanda_id': pool['demanda'], 'escala_id': pool['escala'], 'turno_id': pool['turno'],
             'alocacao_id': pool['alocacao'], 'mapa_id': pool['mapa'], 'servidor_id': pool['servidor'], 'servidores': [pool['servidor']],
             'apreensao_id': pool['apreensao'], 'conector': pool['conector'], 'conector_id': pool['conector'], 'competencia': '2026-09',
             'mes': '2026-09', 'nivel': 'COORDENACAO', 'titulo': 'Sonda de isolamento', 'tipo': 'PLANTAO_EXTERNO', 'inicio': '2026-09-02 08:00',
             'fim': '2026-09-02 12:00', 'motivo': 'Motivo de teste de isolamento com tamanho', 'texto': 'Texto de teste de isolamento',
             'alvo_id': pool['alvo'], 'lancamento_id': pool['lancamento'], 'situacao': 'PAGO', 'data_referencia': '2026-09-01', 'item': 'AUTO_INFRACAO'}
        if fn == 'dfp_salvar_demanda':
            j = {'id': pool['demanda'], 'razaoSocial': 'Sonda'}
        return "'" + json.dumps(j, ensure_ascii=False).replace("'", "''") + "'::jsonb"
    # text
    if nome == 'p_documento_id':
        return f"'{doc}'"
    if nome in ('p_servidor_id', 'p_servidor', 'p_colega', 'p_validador', 'p_diretor_id', 'p_secretario_id', 'p_destino'):
        return f"'{pool['servidor']}'"
    if nome == 'p_conector':
        return f"'{pool['conector']}'"
    if nome == 'p_id':
        return f"'{pool['servidor']}'" if 'definir_ativo' in fn else f"'{doc}'"
    if nome in ('p_mes', 'p_competencia'):
        return "'2026-09'"
    if nome == 'p_cnpj':
        return f"'{pool['cnpj']}'"
    if nome == 'p_razao':
        return "'" + (pool['razao'] or '').replace("'", "''") + "'"
    if nome in ('p_departamento', 'p_fiscalizacao'):
        return "'posturas'"
    if nome in ('p_coord', 'p_coordenacao', 'p_nome', 'p_nome_antigo'):
        return "'Licenciamento'"
    if nome == 'p_numero':
        return f"'{nums[0] if nums else 'X'}'"
    return "'Texto de teste de isolamento entre municípios (sonda)'"


chamadas = []
for f in funcs:
    nomes = f['nomes'] or []
    tipos = f['tipos'] or []
    args = ', '.join(f"{n} => {literal(f['nome'], n, t)}" for n, t in zip(nomes, tipos))
    chamadas.append((f['nome'] + '/' + str(len(nomes)), f"select left(coalesce(public.{f['nome']}({args})::text, '<null>'), 4000)"))

usuarios = json.loads(os.environ['SONDA_USUARIOS']) if os.environ.get('SONDA_USUARIOS') else [('m_admin', '66666666-6666-6666-6666-666666666666'), ('m_fis', '77777777-7777-7777-7777-777777777777')]
driver = ["create schema if not exists aud;", "drop table if exists aud.sonda;",
          "create table aud.sonda (usuario text, funcao text, chamada text, estado text, sqlstate text, saida text);",
          """create or replace function aud.provar(p_usr text, p_sub text, p_fn text, p_sql text) returns void language plpgsql as $$
declare r text; st text; msg text; ok boolean := false;
begin
  begin
    perform set_config('request.jwt.claim.sub', p_sub, true);
    execute 'set local role authenticated';
    execute p_sql into r;
    ok := true;
    raise exception using errcode = 'P0099', message = 'desfazer';
  exception when others then
    get stacked diagnostics st = returned_sqlstate, msg = message_text;
  end;
  execute 'reset role';
  if ok then insert into aud.sonda values (p_usr, p_fn, p_sql, 'SUCESSO', null, r);
  else insert into aud.sonda values (p_usr, p_fn, p_sql, 'ERRO', st, msg); end if;
end $$;"""]
for usr, sub in usuarios:
    for nome, q in chamadas:
        driver.append(f"select aud.provar('{usr}', '{sub}', '{nome}', $sonda${q}$sonda$);")
subprocess.run(PSQL, input='\n'.join(driver), capture_output=True, text=True, check=True)

linhas = sql("select usuario, funcao, estado, coalesce(sqlstate,''), replace(replace(saida, E'\\n', ' '), E'\\t', ' ') from aud.sonda order by funcao, usuario").splitlines()
res = []
for l in linhas:
    usr, fn, estado, st, saida = (l.split('|', 4) + [''] * 5)[:5]
    if estado == 'ERRO':
        low = saida.lower()
        cls = 'BLOQUEADO' if (st in ('42501', 'P0002') or 'não encontrad' in low or 'nao encontrad' in low or 'permiss' in low
                              or 'atribuição' in low or 'exclusiv' in low or 'somente' in low or 'só ' in low or 'apenas' in low
                              or 'não pertence' in low or 'inexistente' in low or 'módulo' in low) else 'ERRO_OUTRO'
    else:
        cls = 'VAZAMENTO?' if any(m and m in saida for m in marcadores + nums) else 'SUCESSO'
    res.append((cls, usr, fn, st, saida[:300]))
with open(OUT, 'w') as fh:
    fh.write('classe\tusuario\tfuncao\tsqlstate\tsaida\n')
    for r in sorted(res):
        fh.write('\t'.join(r) + '\n')
from collections import Counter
print(Counter(r[0] for r in res))
print('pool:', json.dumps(pool, ensure_ascii=False))
