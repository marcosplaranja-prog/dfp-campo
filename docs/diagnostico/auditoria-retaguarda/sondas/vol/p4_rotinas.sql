\timing on
\pset pager off
-- Duração das rotinas agendadas com volume (transação desfeita) e quantos eventos de auditoria cada uma grava (= segura a trava da cadeia, SRV-2)
begin;
select now() as t0 \gset
select left(public.dfp_srv_prod_rotina(null)::text, 300) as prod_rotina;
select count(*) as auditoria_gravada_pela_rotina_prod, (select count(*) from public.dfp_prod_mapas) as mapas, (select count(*) from public.dfp_prod_lancamentos) as lancamentos
  from public.dfp_auditoria where ocorrido_em >= :'t0';
rollback;
begin;
select now() as t0 \gset
select left(public.dfp_srv_integracao_rotina()::text, 300) as integracao_rotina;
select count(*) as auditoria_gravada_pela_rotina_integracao from public.dfp_auditoria where ocorrido_em >= :'t0';
rollback;
