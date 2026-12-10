\pset pager off
\echo '== C1a: 24 reservas de talão em paralelo (6 fiscais x 4), mesma série AUTO: há sobreposição de números?'
create temp table c1 as
select * from aud.paralelo((select jsonb_agg(jsonb_build_object('sub', s.auth_user_id, 'sql', 'select public.dfp_reservar_talao(''AUTO DE INFRAÇÃO'', 25, ''disp-c1'')::text'))
  from public.dfp_servidores s, generate_series(1,4) g where s.id in ('u_fa','u_fb','u_fc','u20_f1','u20_f2','u20_f3')));
select left(resultado, 2) as res, count(*), max(ms) as ms_max from c1 group by 1;
select count(*) as reservas_auto, count(distinct (inicio, fim)) as faixas_distintas,
       (select count(*) from public.dfp_numeracao_reservas a join public.dfp_numeracao_reservas b on a.id < b.id and a.tenant_id = b.tenant_id
         and a.serie = b.serie and a.ano = b.ano and int4range(a.inicio, a.fim, '[]') && int4range(b.inicio, b.fim, '[]')
         where a.tenant_id = 'niteroi-rj') as pares_sobrepostos_no_municipio
  from public.dfp_numeracao_reservas where tenant_id = 'niteroi-rj' and dispositivo_id = 'disp-c1';
\echo '== C1b: limite diário (6 reservas/24h por série) com 12 pedidos simultâneos do MESMO fiscal (u_fc, série INTIMAÇÃO)'
select count(*) as reservas_int_u_fc_antes from public.dfp_numeracao_reservas where servidor_id = 'u_fc' and serie = 'INT' and criada_em > now() - interval '24 hours' and inutilizada_em is null;
create temp table c1b as
select * from aud.paralelo((select jsonb_agg(jsonb_build_object('sub', 'c1c1c1c1-0000-4000-8000-000000000007', 'sql', 'select public.dfp_reservar_talao(''INTIMAÇÃO'', 25, ''disp-c1b'')::text')) from generate_series(1,12)));
select left(resultado, 9) as res, count(*) from c1b group by 1;
select count(*) as reservas_int_u_fc_depois_24h from public.dfp_numeracao_reservas where servidor_id = 'u_fc' and serie = 'INT' and criada_em > now() - interval '24 hours' and inutilizada_em is null;
