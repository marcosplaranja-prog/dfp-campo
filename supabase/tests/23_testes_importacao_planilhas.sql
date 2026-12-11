-- =====================================================================
-- Testes 2.14.3/2.14.5 — IMPORTAÇÃO DE PLANILHAS PELO GESTOR (migrações 20261217000100_importacao_planilhas.sql e
-- 20261218000100_importacao_sem_data.sql).
-- Roda depois do 22 (usa os usuários dos testes anteriores). DADOS 100% FICTÍCIOS (nenhum dado real de planilha entra aqui).
--   I1 permissão: só chefia; fiscal e quem não tem sessão são recusados; tipo, formato e tamanho do lote
--   I2 CPF/CNPJ: dígito verificador (CNPJ alfanumérico incluso), máscara, "N/I", RG/inscrição no lugar do documento
--   I3 empresas: simulação não grava nada; gravação cria; repetida no arquivo; segunda subida não duplica;
--      nunca sobrescreve (só completa campo vazio); documento inválido não entra; auditoria só com contagens
--   I4 fichas: histórico entra concluído NA DATA da vistoria (fora do regime da assinatura); número do arquivo ou IMP-;
--      fiscal por matrícula/nome; matrícula ambígua e desconhecida recusadas (sem "fiscal padrão"); coordenador só da
--      própria coordenação; data futura ou dentro da vigência da assinatura recusada; idempotente; alimenta o banco de empresas;
--      validação Pendente (padrão) ou Validada pela chefia
--   I5 documentos: intimação/notificação/auto em papel numa ficha existente (por nº da ficha ou CNPJ+data); conflitos recusados
--   I6 isolamento entre municípios; privilégios; PROVA POR MUTAÇÃO
--   I8 (2.14.5) ficha sem data entra como "data não informada": sem carimbos de distribuição/campo/conclusão, e eles
--      continuam nulos nas edições seguintes (validação, sincronização); evento novo (redistribuição) carimba normalmente
-- Tudo numa transação desfeita no fim (o banco volta como estava).
-- =====================================================================
\set ON_ERROR_STOP 1

reset role;
select set_config('request.jwt.claim.sub', '', false);

create or replace function teste.v23(p boolean, p_msg text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  if coalesce(current_setting('t23.quieto', true), '') <> 'on' then raise notice 'ok: %', p_msg; end if;
end $$;
create or replace function teste.como23(p_id text) returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', coalesce((select s.auth_user_id::text from public.dfp_servidores s where s.id = p_id), ''), false);
  if p_id is not null then execute 'set role authenticated'; end if;
end $$;
create or replace function teste.falha23(p_sql text, p_estado text, p_contem text, p_msg text) returns void language plpgsql as $$
declare st text; m text; h text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics st = returned_sqlstate, m = message_text, h = pg_exception_hint;
    if st is distinct from p_estado or position(lower(p_contem) in lower(m || ' ' || coalesce(h, ''))) = 0 then
      raise exception 'FALHOU: % — erro inesperado [%] % (dica %)', p_msg, st, m, h;
    end if;
    if coalesce(current_setting('t23.quieto', true), '') <> 'on' then raise notice 'ok: % [% %]', p_msg, st, coalesce(nullif(h, ''), left(m, 60)); end if;
    return;
  end;
  raise exception 'FALHOU: % — deveria ter sido recusado', p_msg;
end $$;
-- data relativa em ISO (hoje − n dias)
create or replace function teste.dia23(n integer) returns text language sql stable as $$ select to_char(current_date - n, 'YYYY-MM-DD') $$;
create or replace function teste.ficha23(p_id text) returns jsonb language sql security definer set search_path = '' as $$
  select to_jsonb(d) from public.dfp_demandas d where d.id = p_id $$;
create or replace function teste.idficha23(p_num text) returns text language sql security definer set search_path = '' as $$
  select d.id from public.dfp_demandas d where d.numero_ficha = p_num and d.tenant_id = 'niteroi-rj' $$;
create or replace function teste.idlinha23(p_linha text) returns text language sql security definer set search_path = '' as $$
  select d.id from public.dfp_demandas d where d.payload->'importacao'->>'linha' = p_linha and d.tenant_id = 'niteroi-rj' $$;
create or replace function teste.alvos23(p_tenant text default 'niteroi-rj') returns bigint language sql security definer set search_path = '' as $$
  select count(*) from public.dfp_alvos where tenant_id = p_tenant $$;
create or replace function teste.alvo23(p_doc text, p_tenant text default 'niteroi-rj') returns jsonb language sql security definer set search_path = '' as $$
  select to_jsonb(a) from public.dfp_alvos a where a.tenant_id = p_tenant and a.documento = p_doc $$;
create or replace function teste.novoalvo23(p_doc text, p_razao text) returns void language sql security definer set search_path = '' as $$
  insert into public.dfp_alvos (tenant_id, documento, razao) values ('niteroi-rj', p_doc, p_razao) $$;
create or replace function teste.exige23(p_id text) returns boolean language sql security definer set search_path = '' as $$
  select app.relatorio_exige_assinatura(d.id, d.concluida_em) from public.dfp_demandas d where d.id = p_id $$;
create or replace function teste.demandas23(p_tenant text default 'niteroi-rj') returns bigint language sql security definer set search_path = '' as $$
  select count(*) from public.dfp_demandas where tenant_id = p_tenant $$;
create or replace function teste.erro_linha23(p_r jsonb, p_linha integer) returns text language sql immutable as $$
  select e->>'mensagem' from jsonb_array_elements(p_r->'erros') e where (e->>'linha')::integer = p_linha $$;
create or replace function teste.mutar23(p_fn regprocedure, p_de text, p_para text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn);
begin
  if position(p_de in d) = 0 then raise exception 'FALHOU: mutação: trecho não encontrado em %: %', p_fn, p_de; end if;
  execute replace(d, p_de, p_para);
end $$;
create or replace function teste.mutante23(p_msg text, p_mutacao text, p_prova text) returns void language plpgsql as $$
declare m text;
begin
  perform teste.como23(null);
  begin
    perform set_config('t23.quieto', 'on', false);
    execute p_prova;
    raise exception 'T23_DESFAZER';
  exception when others then
    get stacked diagnostics m = message_text;
    if m <> 'T23_DESFAZER' then raise exception 'FALHOU: a prova da mutação "%" não passa no código original: %', p_msg, m; end if;
  end;
  begin
    perform set_config('t23.quieto', 'on', false);
    execute p_mutacao;
    execute p_prova;
    raise exception 'T23_VIVO';
  exception when others then
    get stacked diagnostics m = message_text;
    if m = 'T23_VIVO' then raise exception 'FALHOU: mutante SOBREVIVEU — %', p_msg; end if;
    if m like 'FALHOU: mutação: trecho%' then raise exception '%', m; end if;
    raise notice 'ok: mutante morto — % (%)', p_msg, left(regexp_replace(m, '\s+', ' ', 'g'), 110);
  end;
end $$;
grant execute on function teste.exige23(text), teste.novoalvo23(text, text), teste.v23(boolean, text), teste.como23(text), teste.falha23(text, text, text, text), teste.dia23(integer),
  teste.ficha23(text), teste.idficha23(text), teste.idlinha23(text), teste.alvos23(text), teste.alvo23(text, text), teste.demandas23(text),
  teste.erro_linha23(jsonb, integer), teste.mutar23(regprocedure, text, text), teste.mutante23(text, text, text)
  to authenticated, service_role, anon;

begin;
select set_config('t23.aud', (select coalesce(max(id), 0)::text from public.dfp_auditoria), false);
-- a assinatura do relatório passa a valer há 10 dias: fichas concluídas depois disso entram no regime; as históricas, não
update app.assinatura_parametros set valor = to_jsonb(now() - interval '10 days') where chave = 'vigencia_desde';

-- ---------------------------------------------------------------------------------------------------- I1 permissão e formato
select teste.como23('u_fa');
select teste.falha23($$select public.dfp_importar_lote('empresas', '[{"razao":"X"}]'::jsonb, true)$$, '42501', 'DFP_SEM_PERMISSAO', 'I1: o fiscal não importa planilha');
select teste.como23(null);
select teste.falha23($$select public.dfp_importar_lote('empresas', '[{"razao":"X"}]'::jsonb, true)$$, '42501', '', 'I1: sem sessão não importa');
select teste.como23('u_coord');
select teste.falha23($$select public.dfp_importar_lote('outro', '[]'::jsonb)$$, '22023', 'tipo de importação inválido', 'I1: tipo desconhecido');
select teste.falha23($$select public.dfp_importar_lote('empresas', '{"razao":"X"}'::jsonb)$$, '22023', 'lista', 'I1: as linhas vêm em lista');
select teste.falha23($$select public.dfp_importar_lote('empresas', (select jsonb_agg(jsonb_build_object('razao', 'E' || g)) from generate_series(1, 501) g))$$,
  '54000', 'DFP_LOTE_GRANDE', 'I1: no máximo 500 linhas por envio');
do $$ declare r jsonb; begin
  r := public.dfp_importar_lote('empresas', '[]'::jsonb, true);
  perform teste.v23((r->>'total')::int = 0 and (r->>'simulacao')::boolean, 'I1: lote vazio é aceito (nada a fazer)');
  r := public.dfp_importar_lote('empresas', '["texto", 5, {"razao":"Só Esta Presta Ltda","documento":"11.222.333/0001-81"}]'::jsonb, true);
  perform teste.v23((r->>'erros_total')::int = 2 and (r->>'criadas')::int = 1, 'I1: linha que não é objeto vira erro da linha, sem derrubar o lote');
end $$;

-- ---------------------------------------------------------------------------------------------------- I2 CPF/CNPJ
select teste.como23(null);
select teste.v23((app.imp_documento('CNPJ: 11.222.333/0001-81')->>'doc') = '11222333000181', 'I2: CNPJ válido, com prefixo e máscara');
select teste.v23((app.imp_documento('11.222.333/0001-80')->>'ok')::boolean = false, 'I2: CNPJ com dígito errado é recusado');
select teste.v23((app.imp_documento('CPF: 529.982.247-25')->>'doc') = '52998224725', 'I2: CPF válido, com prefixo e máscara');
select teste.v23((app.imp_documento('529.982.247-24')->>'ok')::boolean = false, 'I2: CPF com dígito errado é recusado');
select teste.v23((app.imp_documento('111.111.111-11')->>'ok')::boolean = false and (app.imp_documento('00000000000000')->>'ok')::boolean = false, 'I2: dígitos repetidos são recusados');
select teste.v23((app.imp_documento('12.ABC.345/01DE-35')->>'doc') = '12ABC34501DE35', 'I2: CNPJ alfanumérico (exemplo da Receita) é aceito');
select teste.v23((app.imp_documento('12.ABC.345/01DE-34')->>'ok')::boolean = false, 'I2: CNPJ alfanumérico com dígito errado é recusado');
select teste.v23((app.imp_documento('N/I')->>'ok')::boolean and (app.imp_documento('N/I')->>'doc') is null
                 and (app.imp_documento('')->>'ok')::boolean and (app.imp_documento('xx')->>'ok')::boolean and (app.imp_documento(null)->>'ok')::boolean,
                 'I2: vazio, "N/I" e máscara ("xx") = sem documento, sem erro');
select teste.v23(not (app.imp_documento('RG: 12.345.678')->>'ok')::boolean and not (app.imp_documento('Inscr.: 123456')->>'ok')::boolean
                 and not (app.imp_documento('12345')->>'ok')::boolean, 'I2: RG, inscrição e número curto não são aceitos como documento');
select teste.v23(app.imp_texto('{"a":"  N/I "}'::jsonb, 'a') is null and app.imp_texto('{"a":"S/N"}'::jsonb, 'a') is null
                 and app.imp_texto('{"a":"Rua  A,\n 10"}'::jsonb, 'a') = 'Rua A, 10' and app.imp_texto('{"a":12}'::jsonb, 'a') = '12'
                 and app.imp_texto('{"a":{"x":1}}'::jsonb, 'a') is null, 'I2: texto: "N/I"/"S/N" = vazio; uma linha só; número vira texto; objeto é ignorado');

-- ---------------------------------------------------------------------------------------------------- I3 empresas
select teste.como23('u_coord');
do $$
declare r jsonb; v_antes bigint := teste.alvos23(); v_linhas jsonb; v_a jsonb;
begin
  v_linhas := jsonb_build_array(
    jsonb_build_object('linha', 5,  'razao', 'Empresa Alfa Fictícia Ltda', 'documento', 'CNPJ: 11.222.333/0001-81', 'inscricao', '12345-6', 'endereco', 'Rua Teste Um, 100, sala 2', 'bairro', 'Centro'),
    jsonb_build_object('linha', 6,  'razao', 'Empresa Alfa Fictícia (repetida)', 'documento', '11222333000181'),
    jsonb_build_object('linha', 7,  'razao', 'Feirante Beta Fictício', 'documento', 'CPF: 529.982.247-25', 'endereco', 'Praça Teste, s/n'),
    jsonb_build_object('linha', 8,  'razao', 'Empresa Gama CNPJ Ruim', 'documento', '11.222.333/0001-80'),
    jsonb_build_object('linha', 9,  'razao', '', 'documento', '11.444.777/0001-61'),
    jsonb_build_object('linha', 10, 'razao', 'Sem Identificação Alguma', 'documento', 'N/I', 'inscricao', 'N/I'),
    jsonb_build_object('linha', 11, 'razao', 'Empresa Delta só Inscrição', 'documento', 'N/I', 'inscricao', '98765-4'),
    jsonb_build_object('linha', 12, 'razao', 'Quiosque Épsilon só Endereço', 'endereco', 'Avenida Teste Dois, 200'),
    jsonb_build_object('linha', 13, 'razao', 'Feirante com RG', 'documento', 'RG: 12.345.678'));
  -- simulação: o relatório diz o que vai acontecer e NADA fica gravado
  r := public.dfp_importar_lote('empresas', v_linhas, true, '{"arquivo":"fictício.xlsx"}');
  perform teste.v23((r->>'criadas')::int = 4 and (r->>'ignoradas')::int = 1 and (r->>'erros_total')::int = 4 and (r->>'simulacao')::boolean,
    'I3: simulação — 4 criadas, 1 repetida no arquivo, 4 com erro (relatório: ' || (r - 'avisos')::text || ')');
  perform teste.v23(teste.alvos23() = v_antes, 'I3: a simulação não grava nada no banco de empresas');
  perform teste.v23(teste.erro_linha23(r, 8) like '%dígito verificador%' and teste.erro_linha23(r, 9) like '%razão social%'
                    and teste.erro_linha23(r, 10) like '%informe CNPJ/CPF%' and teste.erro_linha23(r, 13) like '%não é CPF nem CNPJ%',
    'I3: cada erro vem com a linha da planilha e o motivo');
  perform teste.v23(exists (select 1 from jsonb_array_elements(r->'avisos') a where (a->>'linha')::int = 6 and a->>'mensagem' like '%repetida no arquivo%'), 'I3: aviso da linha repetida');
  -- gravação
  r := public.dfp_importar_lote('empresas', v_linhas, false, '{"arquivo":"fictício.xlsx"}');
  perform teste.v23((r->>'criadas')::int = 4 and not (r->>'simulacao')::boolean and teste.alvos23() = v_antes + 4, 'I3: gravação — as 4 válidas entram, as de erro não derrubam o lote');
  v_a := teste.alvo23('11222333000181');
  perform teste.v23(v_a->>'razao' = 'Empresa Alfa Fictícia Ltda' and v_a->>'inscricao' = '123456' and v_a->>'bairro' = 'Centro' and v_a->>'origem' = 'importacao'
                    and v_a->>'endereco' = 'Rua Teste Um, 100, sala 2', 'I3: empresa gravada com documento, inscrição, endereço, bairro e origem');
  perform teste.v23(teste.alvo23('52998224725') is not null, 'I3: feirante (CPF) entra pelo documento');
  -- segunda subida da mesma planilha: nada duplica
  r := public.dfp_importar_lote('empresas', v_linhas, false, '{"arquivo":"fictício.xlsx"}');
  perform teste.v23((r->>'criadas')::int = 0 and (r->>'atualizadas')::int = 0 and (r->>'ignoradas')::int = 5 and teste.alvos23() = v_antes + 4,
    'I3: subir a mesma planilha de novo não duplica nem altera (relatório: ' || (r - 'avisos' - 'erros')::text || ')');
  -- nunca sobrescreve: só completa o que está vazio
  perform teste.novoalvo23('11444777000161', 'Nome Antigo Cadastrado');
  r := public.dfp_importar_lote('empresas', jsonb_build_array(jsonb_build_object('linha', 2, 'razao', 'Nome Novo da Planilha', 'documento', '11.444.777/0001-61',
          'inscricao', '55555-5', 'endereco', 'Rua Completada, 5', 'bairro', 'Icaraí')), false);
  v_a := teste.alvo23('11444777000161');
  perform teste.v23((r->>'atualizadas')::int = 1 and v_a->>'razao' = 'Nome Antigo Cadastrado' and v_a->>'inscricao' = '555555' and v_a->>'endereco' = 'Rua Completada, 5',
    'I3: empresa já cadastrada: completa o que estava vazio e NÃO sobrescreve a razão social');
end $$;
select teste.como23(null);
select teste.v23(not exists (select 1 from public.dfp_auditoria a where a.id > current_setting('t23.aud')::bigint and a.acao = 'IMPORTACAO_PLANILHA' and a.detalhes::text like '%Alfa%'),
  'I3: a auditoria não leva o conteúdo das linhas');
select teste.v23((select count(*) from public.dfp_auditoria a where a.id > current_setting('t23.aud')::bigint and a.acao = 'IMPORTACAO_PLANILHA' and a.detalhes->>'tipo' = 'empresas') = 3
                 and (select (a.detalhes->>'criadas')::int from public.dfp_auditoria a where a.id > current_setting('t23.aud')::bigint and a.acao = 'IMPORTACAO_PLANILHA' order by a.id limit 1) = 4
                 and (select a.papel from public.dfp_auditoria a where a.id > current_setting('t23.aud')::bigint and a.acao = 'IMPORTACAO_PLANILHA' order by a.id limit 1) = 'coordenador',
  'I3: cada gravação deixa trilha (quem, tipo, arquivo e contagens); a simulação não deixa');

-- ---------------------------------------------------------------------------------------------------- I4 fichas
select teste.como23('u_coord');
do $$
declare r jsonb; v_ant bigint := teste.demandas23(); v_alv bigint := teste.alvos23(); v_l jsonb; v_f jsonb; v_id text; v_em text;
begin
  v_l := jsonb_build_array(
    jsonb_build_object('linha', 5, 'fiscal_matricula', '1.000.000-3', 'fiscal_nome', 'Fiscal A', 'data', teste.dia23(40), 'hora', '14:10', 'origem', 'Ofício',
      'numero_ficha', '910001', 'referencia', 'Ficha 910001', 'tipo_acao', '1ª Diligência', 'razao', 'Padaria Importada Um Ltda', 'endereco', 'Rua Histórica, 10',
      'bairro', 'Centro', 'documento', 'CNPJ: 11.444.777/0001-61', 'inscricao', '777777-1', 'alvara', 'Sim', 'situacao', 'Intimado', 'medida', 'Intimação nº 70001',
      'intimacao_num', '70001', 'observacoes', 'Observação fictícia'),
    jsonb_build_object('linha', 6, 'fiscal_nome', 'fiscal  a', 'data', teste.dia23(39), 'hora', 'N/I', 'razao', 'Loja Sem Número Dois', 'endereco', 'Rua Histórica, 20', 'documento', 'N/I'),
    jsonb_build_object('linha', 7, 'fiscal_matricula', '1.000.000-4', 'data', teste.dia23(38), 'razao', 'Loja de Outra Coordenação', 'endereco', 'Rua Histórica, 30'),
    jsonb_build_object('linha', 8, 'fiscal_matricula', '9999999', 'fiscal_nome', 'Ninguém Cadastrado', 'data', teste.dia23(37), 'razao', 'Loja de Fiscal Desconhecido', 'endereco', 'Rua Histórica, 40'),
    jsonb_build_object('linha', 9, 'fiscal_matricula', '1.000.000-9', 'data', teste.dia23(36), 'razao', 'Loja de Matrícula Repetida', 'endereco', 'Rua Histórica, 50'),
    jsonb_build_object('linha', 10, 'fiscal_matricula', '1.000.000-3', 'data', teste.dia23(5), 'razao', 'Loja Dentro da Vigência', 'endereco', 'Rua Histórica, 60'),
    jsonb_build_object('linha', 11, 'fiscal_matricula', '1.000.000-3', 'data', to_char(current_date + 3, 'YYYY-MM-DD'), 'razao', 'Loja no Futuro', 'endereco', 'Rua Histórica, 70'),
    jsonb_build_object('linha', 12, 'fiscal_matricula', '1.000.000-3', 'data', 'N/I', 'razao', 'Loja Sem Data', 'endereco', 'Rua Histórica, 80'),
    jsonb_build_object('linha', 13, 'fiscal_matricula', '1.000.000-3', 'data', teste.dia23(35), 'razao', 'Loja com CNPJ Ruim', 'endereco', 'Rua Histórica, 90', 'documento', '11.444.777/0001-60'),
    jsonb_build_object('linha', 14, 'fiscal_matricula', '1.000.000-3', 'data', teste.dia23(40), 'hora', '14:10', 'numero_ficha', '910001', 'razao', 'Padaria Importada Um Ltda (de novo)'));
  r := public.dfp_importar_lote('fichas', v_l, true, '{"arquivo":"fictício.xlsx"}');
  perform teste.v23((r->>'criadas')::int = 4 and (r->>'ignoradas')::int = 1 and (r->>'erros_total')::int = 5 and teste.demandas23() = v_ant and teste.alvos23() = v_alv,
    'I4: simulação — sem nada gravado (relatório: ' || (r - 'avisos')::text || ')');
  perform teste.v23(teste.erro_linha23(r, 7) like '%outra coordenação%', 'I4: o coordenador não importa ficha de fiscal de outra coordenação');
  perform teste.v23(teste.erro_linha23(r, 8) like '%fiscal não encontrado%' and teste.erro_linha23(r, 8) like '%9999999%', 'I4: fiscal desconhecido é erro com a matrícula (não cai em "fiscal padrão")');
  perform teste.v23(teste.erro_linha23(r, 9) like '%mais de um servidor ativo%', 'I4: matrícula repetida no cadastro é erro (não adivinha)');
  perform teste.v23(teste.erro_linha23(r, 10) like '%relatório assinado passou a valer%', 'I4: data dentro da vigência da assinatura é recusada');
  perform teste.v23(teste.erro_linha23(r, 11) like '%no futuro%', 'I4: data futura é recusada');
  perform teste.v23(teste.erro_linha23(r, 12) is null and exists (select 1 from jsonb_array_elements(r->'avisos') a where (a->>'linha')::int = 12 and a->>'mensagem' like '%data não informada%'),
    'I4: sem data e sem data padrão a linha entra como "data não informada" (2.14.5), com aviso');
  perform teste.v23(teste.erro_linha23(r, 13) is null and exists (select 1 from jsonb_array_elements(r->'avisos') a where (a->>'linha')::int = 13 and a->>'mensagem' like '%documento ignorado%'),
    'I4: CNPJ inválido na ficha: a ficha entra sem o documento, com aviso (o banco de empresas não recebe documento inválido)');
  perform teste.v23(exists (select 1 from jsonb_array_elements(r->'avisos') a where (a->>'linha')::int = 14 and a->>'mensagem' like '%repetida no arquivo%'), 'I4: a mesma ficha duas vezes no arquivo: a segunda é ignorada');
  -- gravação (com a data padrão, a linha sem data também entra)
  r := public.dfp_importar_lote('fichas', v_l, false, jsonb_build_object('arquivo', 'fictício.xlsx', 'data_padrao', teste.dia23(30)));
  perform teste.v23((r->>'criadas')::int = 4 and (r->>'erros_total')::int = 5 and teste.demandas23() = v_ant + 4, 'I4: gravação — com data padrão a linha sem data entra (' || (r - 'avisos' - 'erros')::text || ')');
  v_id := teste.idficha23('910001');
  v_f := teste.ficha23(v_id);
  perform teste.v23(v_f->>'status' = 'Concluída' and v_f->>'fiscal_id' = 'u_fa' and v_f->>'coordenacao' = 'Licenciamento' and v_f->>'validacao_status' = 'Pendente'
                    and v_f->>'cnpj' = '11444777000161' and v_f->>'razao_social' = 'Padaria Importada Um Ltda' and v_f->>'criado_por' = 'u_coord',
    'I4: ficha gravada concluída, do fiscal certo (matrícula com máscara), na coordenação dele, validação Pendente, criada pela chefia');
  v_em := to_char((v_f->>'concluida_em')::timestamptz at time zone app.fuso('niteroi-rj'), 'YYYY-MM-DD HH24:MI');
  perform teste.v23(v_em = teste.dia23(40) || ' 14:10', 'I4: a conclusão é a data e hora REAIS da vistoria (não a do dia da importação): ' || v_em);
  perform teste.v23(not teste.exige23(v_id), 'I4: a ficha histórica NÃO entra no regime da assinatura do relatório');
  perform teste.v23(v_f->'payload'->>'intimadoNum' = '70001' and (v_f->'payload'->>'intimado')::boolean and v_f->'payload'->>'data' = teste.dia23(40)
                    and v_f->'payload'->>'canal' = 'Ofício' and v_f->'payload'->>'inscricaoMunicipal' = '777777-1' and v_f->'payload'->'importacao'->>'arquivo' = 'fictício.xlsx',
    'I4: o nº da intimação em papel e os demais dados vão para o corpo da ficha (a consulta de documentos lê de lá)');
  perform teste.v23(teste.alvo23('11444777000161') is not null and teste.alvos23() > v_alv, 'I4: a ficha alimenta o banco de empresas (gatilho do alvo)');
  v_f := teste.ficha23(teste.idlinha23('6'));
  perform teste.v23(v_f->>'numero_ficha' like 'IMP-%' and v_f->>'fiscal_id' = 'u_fa' and (v_f->'payload'->>'horaEstimada')::boolean and v_f->'payload'->>'horario' = '09:00',
    'I4: sem número no arquivo a ficha leva IMP-<código> (não gasta a numeração oficial); fiscal achado pelo nome; hora ausente marcada como estimada');
  v_f := teste.ficha23(teste.idlinha23('12'));
  perform teste.v23((v_f->'payload'->>'dataEstimada')::boolean and v_f->'payload'->>'data' = teste.dia23(30), 'I4: data padrão marcada como estimada');
  v_f := teste.ficha23(teste.idlinha23('13'));
  perform teste.v23(v_f->>'cnpj' = '' and v_f->'payload'->>'documentoInformado' = '11.444.777/0001-60', 'I4: documento inválido não vai para a ficha (fica só o texto informado)');
  -- idempotência
  r := public.dfp_importar_lote('fichas', v_l, false, jsonb_build_object('arquivo', 'fictício.xlsx', 'data_padrao', teste.dia23(30)));
  perform teste.v23((r->>'criadas')::int = 0 and (r->>'ignoradas')::int = 5 and teste.demandas23() = v_ant + 4, 'I4: subir a mesma planilha de novo não duplica fichas');
  perform teste.v23(exists (select 1 from jsonb_array_elements(r->'avisos') a where a->>'mensagem' like '%já importada%'), 'I4: o relatório avisa "já importada antes"');
  -- fiscal sem cadastro, quando o gestor permite
  r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('linha', 8, 'fiscal_matricula', '9999999', 'fiscal_nome', 'Ninguém Cadastrado', 'data', teste.dia23(37),
        'razao', 'Loja de Fiscal Desconhecido', 'endereco', 'Rua Histórica, 40')), false, '{"permitir_sem_fiscal":true}');
  v_f := teste.ficha23(teste.idlinha23('8'));
  perform teste.v23((r->>'criadas')::int = 1 and v_f->>'fiscal_id' is null and v_f->'payload'->>'fiscalNomeOrigem' = 'Ninguém Cadastrado'
                    and exists (select 1 from jsonb_array_elements(r->'avisos') a where a->>'mensagem' like '%sem fiscal designado%'),
    'I4: com "importar mesmo sem fiscal" a ficha entra sem fiscal, guardando o nome de origem, com aviso');
  -- a opção "coordenação" não leva a ficha do coordenador para fora da coordenação dele
  r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(20), 'razao', 'Loja Coord', 'endereco', 'Rua X, 1')),
        false, '{"coordenacao":"Publicidade"}');
  perform teste.v23((r->>'criadas')::int = 0 and teste.erro_linha23(r, 1) like '%própria coordenação%', 'I4: a opção "coordenação" não leva a ficha para fora da coordenação do coordenador');
end $$;
-- o fiscal enxerga a ficha importada dele, e só a dele
select teste.como23('u_fa');
select teste.v23((select count(*) from public.dfp_demandas d where d.numero_ficha = '910001') = 1, 'I4: o fiscal vê a ficha importada em seu nome');
select teste.como23('u_fb');
select teste.v23((select count(*) from public.dfp_demandas d where d.numero_ficha = '910001') = 0, 'I4: outro fiscal não vê a ficha importada de colega');
-- a direção/administração importa para qualquer coordenação e pode marcar como validada
select teste.como23('u_admin');
do $$
declare r jsonb; v_f jsonb;
begin
  r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('linha', 3, 'fiscal_matricula', '1.000.000-4', 'data', teste.dia23(41), 'hora', '09:30', 'numero_ficha', '910002',
        'razao', 'Placa Fictícia Ltda', 'endereco', 'Rua Histórica, 100', 'documento', '11.222.333/0001-81', 'auto_num', 'AI-2026-0001', 'tipo_acao', 'Retorno')),
        false, '{"arquivo":"fictício.xlsx","validacao":"Validada"}');
  v_f := teste.ficha23(teste.idficha23('910002'));
  perform teste.v23((r->>'criadas')::int = 1 and v_f->>'fiscal_id' = 'u_fb' and v_f->>'coordenacao' = 'Publicidade' and v_f->>'validacao_status' = 'Validada'
                    and v_f->>'validacao_autor_id' = 'u_admin' and v_f->'payload'->>'validacaoAutor' = 'ADMIN TESTE' and (v_f->'payload'->>'autuado')::boolean
                    and v_f->'payload'->>'autuadoNum' = 'AI-2026-0001' and v_f->>'tipo_vistoria' = 'REVISTORIA',
    'I4: a administração importa de qualquer coordenação e, se quiser, grava como Validada (autor = quem importou); "Retorno" vira revistoria');
  perform teste.v23((select count(*) from public.dfp_alvos a where a.tenant_id = 'niteroi-rj' and a.documento = '11222333000181') = 1, 'I4: a ficha reaproveita a empresa já cadastrada (sem duplicar)');
end $$;

-- ---------------------------------------------------------------------------------------------------- I5 documentos fiscais em papel
select teste.como23('u_coord');
do $$
declare r jsonb; v_f jsonb;
begin
  r := public.dfp_importar_lote('documentos', jsonb_build_array(
      jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910001'),
      jsonb_build_object('linha', 3, 'tipo', 'Intimação', 'numero', '70001', 'ficha', '910001'),
      jsonb_build_object('linha', 4, 'tipo', 'Intimação', 'numero', '70099', 'ficha', '910001'),
      jsonb_build_object('linha', 5, 'tipo', 'Auto de Infração', 'numero', 'AI-9', 'documento', '11.444.777/0001-61', 'data', teste.dia23(40)),
      jsonb_build_object('linha', 6, 'tipo', 'Intimação', 'numero', 'INT-X', 'ficha', '000000'),
      jsonb_build_object('linha', 7, 'tipo', 'Multa', 'numero', 'M-1', 'ficha', '910001'),
      jsonb_build_object('linha', 8, 'tipo', 'Intimação', 'ficha', '910001'),
      jsonb_build_object('linha', 9, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910001'),
      jsonb_build_object('linha', 10, 'tipo', 'Intimação', 'numero', '70555', 'ficha', 'IMP-NAOEXISTE'),
      jsonb_build_object('linha', 11, 'tipo', 'Intimação', 'numero', 'INT-Y')),
    true);
  perform teste.v23((r->>'atualizadas')::int = 2 and (r->>'ignoradas')::int = 2 and (r->>'erros_total')::int = 6, 'I5: simulação (' || (r - 'avisos')::text || ')');
  perform teste.v23(teste.erro_linha23(r, 4) like '%já tem outro número%', 'I5: a ficha que já tem outra intimação não é sobrescrita');
  perform teste.v23(teste.erro_linha23(r, 6) like '%não encontrada%' and teste.erro_linha23(r, 7) like '%tipo do documento%' and teste.erro_linha23(r, 8) like '%número do documento%'
                    and teste.erro_linha23(r, 11) like '%nº da ficha%', 'I5: ficha inexistente, tipo desconhecido, sem número e sem como achar a ficha são erros da linha');
  perform teste.v23(coalesce(teste.ficha23(teste.idficha23('910001'))->'payload'->>'notificadoNum', '') = '', 'I5: a simulação não alterou a ficha');
  r := public.dfp_importar_lote('documentos', jsonb_build_array(
      jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910001'),
      jsonb_build_object('linha', 5, 'tipo', 'Auto de Infração', 'numero', 'AI-9', 'documento', '11.444.777/0001-61', 'data', teste.dia23(40))), false);
  v_f := teste.ficha23(teste.idficha23('910001'));
  perform teste.v23((r->>'atualizadas')::int = 2 and v_f->'payload'->>'notificadoNum' = 'NOT-1' and (v_f->'payload'->>'notificado')::boolean
                    and v_f->'payload'->>'autuadoNum' = 'AI-9' and (v_f->'payload'->>'autuado')::boolean and v_f->'payload'->>'intimadoNum' = '70001',
    'I5: gravação — notificação por nº da ficha, auto por CNPJ+data; a intimação anterior continua');
  r := public.dfp_importar_lote('documentos', jsonb_build_array(jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910001')), false);
  perform teste.v23((r->>'ignoradas')::int = 1 and (r->>'atualizadas')::int = 0, 'I5: repetir o mesmo documento não altera a ficha');
  r := public.dfp_importar_lote('documentos', jsonb_build_array(jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910002')), false);
  perform teste.v23(teste.erro_linha23(r, 2) like '%outra coordenação%', 'I5: o coordenador não mexe em ficha de outra coordenação');
end $$;
select teste.como23('u_admin');
do $$ declare r jsonb; begin
  r := public.dfp_importar_lote('documentos', jsonb_build_array(jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-1', 'ficha', '910002')), false);
  perform teste.v23(teste.erro_linha23(r, 2) like '%já está em outra ficha%', 'I5: o mesmo número de documento não vai para duas fichas');
  r := public.dfp_importar_lote('documentos', jsonb_build_array(jsonb_build_object('linha', 2, 'tipo', 'Notificação', 'numero', 'NOT-2', 'ficha', '910002')), false);
  perform teste.v23((r->>'atualizadas')::int = 1, 'I5: a administração anexa o documento à ficha de qualquer coordenação');
end $$;

-- ---------------------------------------------------------------------------------------------------- I6 isolamento, privilégios, mutação
select teste.como23('m_admin');
do $$
declare r jsonb; v_alv_n bigint := teste.alvos23('niteroi-rj');
begin
  r := public.dfp_importar_lote('empresas', jsonb_build_array(jsonb_build_object('razao', 'Empresa Alfa de Manaus', 'documento', '11.222.333/0001-81')), false);
  perform teste.v23((r->>'criadas')::int = 1 and teste.alvos23('niteroi-rj') = v_alv_n and (teste.alvo23('11222333000181', 'manaus-am')->>'razao') = 'Empresa Alfa de Manaus'
                    and (teste.alvo23('11222333000181', 'niteroi-rj')->>'razao') is distinct from 'Empresa Alfa de Manaus', 'I6: o mesmo CNPJ em outro município é outro cadastro; um município não mexe no do outro');
  r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(40), 'razao', 'Loja Cruzada', 'endereco', 'Rua Y, 2')), false);
  perform teste.v23((r->>'criadas')::int = 0 and teste.erro_linha23(r, 1) like '%fiscal não encontrado%', 'I6: fiscal de outro município não é achado');
  r := public.dfp_importar_lote('documentos', jsonb_build_array(jsonb_build_object('tipo', 'Intimação', 'numero', 'X-1', 'ficha', '910001')), false);
  perform teste.v23((r->>'atualizadas')::int = 0 and teste.erro_linha23(r, 1) like '%não encontrada%', 'I6: ficha de outro município não é achada');
end $$;
select teste.como23(null);
select teste.v23(not has_function_privilege('anon', 'public.dfp_importar_lote(text, jsonb, boolean, jsonb)', 'execute') and has_function_privilege('authenticated', 'public.dfp_importar_lote(text, jsonb, boolean, jsonb)', 'execute')
                 and not has_function_privilege('authenticated', 'app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)', 'execute')
                 and not has_function_privilege('authenticated', 'app.imp_linha_empresa(public.dfp_servidores, jsonb, text[])', 'execute')
                 and not has_function_privilege('authenticated', 'app.demandas_importacao()', 'execute'),
  'I6: só usuário logado chama a RPC; as auxiliares e o gatilho não são chamáveis pelo app');
select teste.v23(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                              where ((n.nspname = 'app' and (p.proname like 'imp\_%' or p.proname = 'demandas_importacao')) or (n.nspname = 'public' and p.proname = 'dfp_importar_lote'))
                                and (not (p.prosecdef or p.provolatile = 'i')
                                     or not exists (select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) c where c like 'search_path=%'))),
  'I6: as funções da importação são SECURITY DEFINER (as puras, imutáveis) e têm search_path fixo');
select teste.v23((select count(*) from pg_trigger t where t.tgrelid = 'public.dfp_demandas'::regclass and t.tgname = 'dfp_demandas_zy_importacao') = 1, 'I6: gatilho da importação instalado uma vez');
-- fora da importação o gatilho não mexe na conclusão (a ficha criada pelo app continua com a hora de agora)
select teste.como23('u_fa');
select public.dfp_salvar_demanda(jsonb_build_object('id', 't23_normal', 'data', teste.dia23(0), 'horario', '10:00', 'canal', 'Ofício', 'tipoAcao', '1ª Diligência', 'razaoSocial', 'Loja Normal Fictícia',
  'endereco', 'Rua Z, 3', 'status', 'Concluída')) is not null;
select teste.como23(null);
select teste.v23(abs(extract(epoch from (now() - (select concluida_em from public.dfp_demandas where id = 't23_normal')))) < 60, 'I6: ficha criada pelo app continua concluída "agora" (o gatilho só age dentro da importação)');
select teste.v23(coalesce(current_setting('dfp.importacao', true), '') = '', 'I6: a marca da importação não vaza para a sessão depois da RPC');

-- I8 (2.14.5): ficha sem data entra como "data não informada"
do $$
declare r jsonb; v_f jsonb; v_id text; v_id2 text;
begin
  perform teste.como23('u_coord');
  r := public.dfp_importar_lote('fichas', jsonb_build_array(
         jsonb_build_object('linha', 1, 'fiscal_matricula', '1.000.000-3', 'data', 'N/I', 'numero_ficha', 'SD-1', 'razao', 'Loja Sem Data Um', 'endereco', 'Rua Sem Data, 1'),
         jsonb_build_object('linha', 2, 'fiscal_matricula', '1.000.000-3', 'hora', '10:30', 'numero_ficha', 'SD-2', 'razao', 'Loja Sem Data Dois', 'endereco', 'Rua Sem Data, 2')),
       false, '{"arquivo":"sem-data-ficticio.xlsx"}');
  perform teste.v23((r->>'criadas')::int = 2 and (r->>'erros_total')::int = 0, 'I8: as duas linhas sem data entram (' || (r - 'avisos')::text || ')');
  v_id := teste.idficha23('SD-1'); v_f := teste.ficha23(v_id);
  perform teste.v23(v_f->'payload'->>'data' = '' and v_f->'payload'->>'dataCriacao' = '' and (v_f->'payload'->>'dataNaoInformada')::boolean
                    and v_f->'payload'->>'horario' = '' and not (v_f->'payload' ? 'dataEstimada') and not (v_f->'payload' ? 'horaEstimada'),
    'I8: corpo da ficha sem data e sem hora inventadas, com a marca dataNaoInformada');
  perform teste.v23(v_f->>'status' = 'Concluída' and v_f->>'fiscal_id' = 'u_fa' and v_f->>'concluida_em' is null and v_f->>'campo_inicio_em' is null and v_f->>'distribuida_em' is null,
    'I8: concluída e do fiscal certo, mas sem carimbo de distribuição, de campo e de conclusão (não conta em período nenhum)');
  perform teste.v23(not teste.exige23(v_id), 'I8: fora do regime da assinatura do relatório');
  v_id2 := teste.idficha23('SD-2');
  perform teste.v23(teste.ficha23(v_id2)->'payload'->>'horario' = '10:30' and teste.ficha23(v_id2)->'payload'->>'data' = '', 'I8: a hora informada é guardada mesmo sem data');
  -- a mesma planilha de novo não duplica (a chave da linha sem data é estável)
  r := public.dfp_importar_lote('fichas', jsonb_build_array(
         jsonb_build_object('linha', 1, 'fiscal_matricula', '1.000.000-3', 'razao', 'Loja Sem Data Três', 'endereco', 'Rua Sem Data, 3')), false);
  r := public.dfp_importar_lote('fichas', jsonb_build_array(
         jsonb_build_object('linha', 1, 'fiscal_matricula', '1.000.000-3', 'razao', 'Loja Sem Data Três', 'endereco', 'Rua Sem Data, 3')), false);
  perform teste.v23((r->>'criadas')::int = 0 and (r->>'ignoradas')::int = 1, 'I8: sem número e sem data, subir de novo não duplica');
  -- edições seguintes (validação pela chefia, sincronização do corpo) NÃO carimbam "agora"
  perform teste.como23(null);
  update public.dfp_demandas set validacao_status = 'Validada', validacao_autor_id = 'u_coord', validacao_em = now(),
         payload = payload || '{"validacaoStatus":"Validada","relatorio":"revisto"}'::jsonb where id = v_id;
  v_f := teste.ficha23(v_id);
  perform teste.v23(v_f->>'validacao_status' = 'Validada' and v_f->>'concluida_em' is null and v_f->>'campo_inicio_em' is null and v_f->>'distribuida_em' is null,
    'I8: validar/editar a ficha sem data não lhe dá a data de hoje (os carimbos continuam nulos)');
  -- evento novo carimba: redistribuir para outro fiscal
  update public.dfp_demandas set fiscal_id = 'u_fb' where id = v_id2;
  v_f := teste.ficha23(v_id2);
  perform teste.v23(v_f->>'distribuida_em' is not null and v_f->>'concluida_em' is null, 'I8: redistribuir para outro fiscal carimba a distribuição (evento novo); a conclusão segue nula');
  -- ficha comum (sem a marca) segue a regra de sempre: conclusão vazia recebe "agora" no UPDATE
  perform set_config('session_replication_role', 'replica', true);
  update public.dfp_demandas set concluida_em = null where id = teste.idficha23('910001');
  perform set_config('session_replication_role', 'origin', true);
  update public.dfp_demandas set payload = payload || '{"relatorio":"x"}'::jsonb where id = teste.idficha23('910001');
  perform teste.v23(teste.ficha23(teste.idficha23('910001'))->>'concluida_em' is not null, 'I8: a preservação do nulo vale só para a ficha "data não informada"');
end $$;

-- PROVA POR MUTAÇÃO — cada regra tem de ser a responsável pelo resultado
-- I7 (revisão): "Validada" só com ficha concluída; nº de ficha repetido (as séries PROV-/TESTE- ficam fora do índice único) não
-- liga o documento a uma ficha qualquer
do $$ declare r jsonb; begin
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(50), 'razao', 'Loja Validada Aberta', 'endereco', 'Rua V, 1')),
              true, '{"status":"Em atendimento","validacao":"Validada"}');
       perform teste.v23((r->>'erros_total')::int = 1 and teste.erro_linha23(r, 1) like '%só ficha concluída%', 'I7: ficha não concluída não entra como Validada');
end $$;
do $$ declare r jsonb; begin
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(52), 'numero_ficha', 'PROV-T23DUP',
              'razao', 'Loja Duplicada A', 'endereco', 'Rua D, 1')), false);
       perform teste.como23(null);
       perform set_config('session_replication_role', 'replica', true);
       update public.dfp_demandas set numero_ficha = 'PROV-T23DUP' where id = teste.idficha23('910002');
       perform set_config('session_replication_role', 'origin', true);
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('documentos', '[{"tipo":"Intimação","numero":"INT-T23-DUP","ficha":"PROV-T23DUP"}]'::jsonb, true);
       perform teste.v23((r->>'erros_total')::int = 1 and teste.erro_linha23(r, 1) like '%mais de uma ficha com o nº%', 'I7: documento com nº de ficha repetido é recusado (não cai numa ficha qualquer)');
end $$;
select teste.mutante23('"Validada" só com ficha concluída',
  $m$select teste.mutar23('app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)'::regprocedure, 'if v_valid = ''Validada'' and v_status <> ''Concluída'' then', 'if false then')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(50), 'razao', 'Loja Validada Aberta', 'endereco', 'Rua V, 1')),
              true, '{"status":"Em atendimento","validacao":"Validada"}');
       perform teste.v23((r->>'erros_total')::int = 1, 'prova');
     end $x$$p$);
select teste.mutante23('nº de ficha repetido é recusado nos documentos',
  $m$select teste.mutar23('app.imp_linha_documento(public.dfp_servidores, jsonb, text[])'::regprocedure, 'if v_n > 1 then raise exception ''DFP: mais de uma ficha com o nº', 'if false then raise exception ''DFP: mais de uma ficha com o nº')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(52), 'numero_ficha', 'PROV-T23DUP',
              'razao', 'Loja Duplicada A', 'endereco', 'Rua D, 1')), false);
       perform teste.como23(null);
       perform set_config('session_replication_role', 'replica', true);
       update public.dfp_demandas set numero_ficha = 'PROV-T23DUP' where id = teste.idficha23('910002');
       perform set_config('session_replication_role', 'origin', true);
       perform teste.como23('u_admin');
       r := public.dfp_importar_lote('documentos', '[{"tipo":"Intimação","numero":"INT-T23-DUP","ficha":"PROV-T23DUP"}]'::jsonb, true);
       perform teste.v23((r->>'erros_total')::int = 1, 'prova');
     end $x$$p$);
select teste.mutante23('a data histórica depende do gatilho da importação',
  $m$select teste.mutar23('app.demandas_importacao()'::regprocedure, 'new.concluida_em := case when new.status = ''Concluída'' then v_em end;', 'null;')$m$,
  $p$do $x$ declare r jsonb; v_id text; begin
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(45), 'hora', '08:00', 'numero_ficha', 'MUT-1', 'razao', 'Loja Mutação', 'endereco', 'Rua M, 1')), false);
       v_id := teste.idficha23('MUT-1');
       perform teste.v23(to_char((teste.ficha23(v_id)->>'concluida_em')::timestamptz at time zone app.fuso('niteroi-rj'), 'YYYY-MM-DD') = teste.dia23(45), 'prova');
     end $x$$p$);
select teste.mutante23('ficha sem data entra sem carimbo de conclusão (marca da importação)',
  $m$select teste.mutar23('app.demandas_importacao()'::regprocedure, 'new.distribuida_em := null; new.campo_inicio_em := null; new.concluida_em := null;', 'null;')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'numero_ficha', 'MUT-SD1', 'razao', 'Loja Mutação SD', 'endereco', 'Rua M, 7')), false);
       perform teste.v23((r->>'criadas')::int = 1 and teste.ficha23(teste.idficha23('MUT-SD1'))->>'concluida_em' is null, 'prova');
     end $x$$p$);
select teste.mutante23('a ficha sem data não ganha a data de hoje na edição seguinte',
  $m$select teste.mutar23('app.demandas_importacao()'::regprocedure, 'and old.concluida_em is null then new.concluida_em := null; end if;', 'and false then null; end if;')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'numero_ficha', 'MUT-SD2', 'razao', 'Loja Mutação SD2', 'endereco', 'Rua M, 8')), false);
       perform teste.como23(null);
       update public.dfp_demandas set payload = payload || '{"relatorio":"y"}'::jsonb where id = teste.idficha23('MUT-SD2');
       perform teste.v23(teste.ficha23(teste.idficha23('MUT-SD2'))->>'concluida_em' is null, 'prova');
     end $x$$p$);
select teste.mutante23('o dígito verificador do CPF é conferido',
  $m$select teste.mutar23('app.imp_documento(text)'::regprocedure, 'if d1 = substr(d, 10, 1)::integer and d2 = substr(d, 11, 1)::integer then', 'if true then')$m$,
  $p$select teste.v23((app.imp_documento('529.982.247-24')->>'ok')::boolean = false, 'prova')$p$);
select teste.mutante23('só a chefia importa',
  $m$select teste.mutar23('public.dfp_importar_lote(text, jsonb, boolean, jsonb)'::regprocedure, 'if v_me.role not in (''coordenador'', ''diretor'', ''admin'') then', 'if false then')$m$,
  $p$do $x$ begin
       perform teste.como23('u_fa');
       perform teste.falha23($q$select public.dfp_importar_lote('empresas', '[{"razao":"X"}]'::jsonb, true)$q$, '42501', 'DFP_SEM_PERMISSAO', 'prova');
     end $x$$p$);
select teste.mutante23('a simulação desfaz a linha',
  $m$select teste.mutar23('public.dfp_importar_lote(text, jsonb, boolean, jsonb)'::regprocedure, 'if v_sim then raise exception ''simulacao'' using errcode = ''DFPS1''; end if;', 'null;')$m$,
  $p$do $x$ declare a bigint; begin
       perform teste.como23('u_coord'); a := teste.alvos23();
       perform public.dfp_importar_lote('empresas', '[{"razao":"Mutação Sim Ltda","documento":"111.444.777-35"}]'::jsonb, true);
       perform teste.v23(teste.alvos23() = a, 'prova');
     end $x$$p$);
select teste.mutante23('o coordenador só importa da própria coordenação',
  $m$select teste.mutar23('app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)'::regprocedure, 'if v_f.id is not null and lower(btrim(v_f.coord)) is distinct from lower(btrim(p_me.coord)) then', 'if false then')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-4', 'data', teste.dia23(44), 'razao', 'Loja Mutação 2', 'endereco', 'Rua M, 2')), true);
       perform teste.v23((r->>'erros_total')::int = 1, 'prova');
     end $x$$p$);
select teste.mutante23('data dentro da vigência da assinatura é recusada',
  $m$select teste.mutar23('app.imp_linha_ficha(public.dfp_servidores, jsonb, jsonb, text[], text, integer)'::regprocedure, 'if v_status = ''Concluída'' and v_vig is not null and v_em >= v_vig then', 'if false then')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('fichas', jsonb_build_array(jsonb_build_object('fiscal_matricula', '1.000.000-3', 'data', teste.dia23(3), 'razao', 'Loja Mutação 3', 'endereco', 'Rua M, 3')), true);
       perform teste.v23((r->>'erros_total')::int = 1, 'prova');
     end $x$$p$);
select teste.mutante23('importação não sobrescreve empresa cadastrada',
  $m$select teste.mutar23('app.imp_linha_empresa(public.dfp_servidores, jsonb, text[])'::regprocedure, 'razao = case when a.razao = '''' then v_razao else a.razao end', 'razao = v_razao')$m$,
  $p$do $x$ declare r jsonb; begin
       perform teste.como23(null);
       perform teste.novoalvo23('11144477735', 'Nome Antigo B');
       perform teste.como23('u_coord');
       r := public.dfp_importar_lote('empresas', '[{"razao":"Nome Mutante","documento":"111.444.777-35","endereco":"Rua Nova Mutante, 9"}]'::jsonb, false);
       perform teste.v23((r->>'atualizadas')::int = 1 and (teste.alvo23('11144477735')->>'razao') = 'Nome Antigo B' and (teste.alvo23('11144477735')->>'endereco') = 'Rua Nova Mutante, 9', 'prova');
     end $x$$p$);

reset role;
rollback;
select teste.v23(not exists (select 1 from public.dfp_demandas where id like 'imp\_%') and not exists (select 1 from public.dfp_alvos where origem = 'importacao'),
  'teste 23 desfeito por inteiro (banco devolvido como o 22 deixou)');
select set_config('request.jwt.claim.sub', '', false);
