-- DFP Campo v2.10 — talão digital: faixas INUTILIZADAS (por exemplo, de um aparelho trocado ou perdido) deixam de contar
-- no limite de 6 reservas por tipo a cada 24 horas. Assim a chefia destrava o fiscal inutilizando as faixas abandonadas,
-- com motivo e registro na auditoria, sem afrouxar o limite.
create or replace function public.dfp_reservar_talao(p_tipo text, p_qtd integer default 10, p_dispositivo_id text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_me public.dfp_servidores := app.exigir_servidor();
  v_serie text; v_ano integer; v_ini integer; v_fim integer; v_id uuid; v_abertas integer; v_nums jsonb;
begin
  if p_qtd is null or p_qtd < 1 or p_qtd > 25 then raise exception 'DFP: reserve entre 1 e 25 números por vez'; end if;
  v_serie := app.serie_do_tipo(p_tipo);
  if v_serie is null then raise exception 'DFP: tipo de talão inválido: %', p_tipo; end if;
  if v_serie = 'FICHA' then
    v_serie := 'FICHA:' || v_me.id; v_ano := 0;
  else
    v_ano := extract(year from app.hoje(v_me.tenant_id))::integer;
  end if;
  select count(*) into v_abertas from public.dfp_numeracao_reservas r
   where r.servidor_id = v_me.id and r.serie = v_serie and r.criada_em > now() - interval '24 hours'
     and r.inutilizada_em is null;   -- v2.10: faixa inutilizada pela chefia (aparelho trocado/perdido) não conta no limite
  if v_abertas >= 6 then
    raise exception 'DFP: limite diário de reservas atingido para % — fale com a chefia', p_tipo using errcode = '54000';
  end if;
  select a.inicio, a.fim into v_ini, v_fim from app.alocar_numeros(v_me.tenant_id, v_serie, v_ano, p_qtd) a;
  insert into public.dfp_numeracao_reservas (tenant_id, serie, ano, inicio, fim, servidor_id, dispositivo_id)
  values (v_me.tenant_id, v_serie, v_ano, v_ini, v_fim, v_me.id, left(p_dispositivo_id, 80))
  returning id into v_id;
  select jsonb_agg(jsonb_build_object('seq', g, 'numero', app.formatar_numero(v_me.tenant_id, v_serie, v_ano, g)) order by g)
    into v_nums from generate_series(v_ini, v_fim) g;
  perform app.auditar('RESERVAR_TALAO', 'numeracao', v_id::text,
                      jsonb_build_object('serie', v_serie, 'ano', v_ano, 'inicio', v_ini, 'fim', v_fim), v_me.tenant_id);
  return jsonb_build_object('reserva_id', v_id, 'tipo', upper(p_tipo), 'serie', v_serie, 'ano', v_ano, 'numeros', v_nums);
end $$;
revoke all on function public.dfp_reservar_talao(text, integer, text) from public, anon;
grant execute on function public.dfp_reservar_talao(text, integer, text) to authenticated, service_role;
select app.instalar_trava_sandbox();
