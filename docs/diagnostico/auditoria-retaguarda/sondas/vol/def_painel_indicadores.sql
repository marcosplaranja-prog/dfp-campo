CREATE OR REPLACE FUNCTION public.dfp_painel_indicadores(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_me public.dfp_servidores := app.painel_exigir();
  v_p jsonb := p;
begin
  if coalesce(p->>'de', '') = '' and coalesce(p->>'ate', '') = '' then
    v_p := p || jsonb_build_object('de', to_char(app.hoje(v_me.tenant_id) - 90, 'YYYY-MM-DD'));
  end if;
  return (
    with d as (select * from app.painel_demandas(v_me, v_p)),
    conc as (select d.*, app.desfecho_demanda(d.id, d.payload) as desfecho from d where d.status = 'Concluída'),
    cron as (
      select x.chave, x.tipo, x.n, x.razao, x.bairro from (
        select 'cnpj:' || o.cnpj as chave, 'CNPJ' as tipo, count(*) as n, max(o.razao_social) as razao, max(o.bairro) as bairro
          from public.dfp_demandas o where o.tenant_id = v_me.tenant_id and o.cnpj <> '' and length(o.cnpj) >= 11
           and o.created_at >= now() - interval '12 months' group by o.cnpj having count(*) >= 3
        union all
        select 'end:' || o.endereco_norm, 'endereço', count(*), max(o.razao_social), max(o.bairro)
          from public.dfp_demandas o where o.tenant_id = v_me.tenant_id and o.endereco_norm is not null
           and o.created_at >= now() - interval '12 months' group by o.endereco_norm having count(*) >= 3) x
      order by x.n desc limit 5)
    select jsonb_build_object(
      'periodo', jsonb_build_object('de', v_p->>'de', 'ate', v_p->>'ate'),
      'lead_time', jsonb_build_object(
        'triagem_dias', round(avg(extract(epoch from (distribuida_em - created_at)) / 86400)::numeric, 1),
        'campo_dias', round(avg(extract(epoch from (concluida_em - distribuida_em)) / 86400) filter (where concluida_em is not null)::numeric, 1),
        'validacao_dias', round(avg(extract(epoch from (validacao_em - concluida_em)) / 86400) filter (where validacao_status = 'Validada' and validacao_em >= concluida_em)::numeric, 1),
        'amostra', count(*) filter (where distribuida_em is not null)),
      'retrabalho', jsonb_build_object(
        'devolvidas', count(*) filter (where devolucoes > 0),
        'avaliadas', count(*) filter (where devolucoes > 0 or validacao_status = 'Validada'),
        'pct', round(100.0 * count(*) filter (where devolucoes > 0) / nullif(count(*) filter (where devolucoes > 0 or validacao_status = 'Validada'), 0), 1)),
      'desfechos', (select jsonb_build_object(
          'Notificado', count(*) filter (where desfecho = 'Notificado'), 'Orientado', count(*) filter (where desfecho = 'Orientado'),
          'Intimado', count(*) filter (where desfecho = 'Intimado'), 'Autuado', count(*) filter (where desfecho = 'Autuado'),
          'Regularizado', count(*) filter (where desfecho = 'Regularizado'), 'Improcedente', count(*) filter (where desfecho = 'Improcedente'),
          'Sem desfecho', count(*) filter (where desfecho is null)) from conc),
      'radar', coalesce((select jsonb_agg(jsonb_build_object('tipo', c.tipo, 'ocorrencias', c.n, 'razao', c.razao, 'bairro', c.bairro)) from cron c), '[]'::jsonb),
      'total', count(*))
    from d);
end $function$

