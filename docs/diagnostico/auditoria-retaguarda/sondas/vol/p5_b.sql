\timing on
begin; set local statement_timeout = '150s'; set local role authenticated; select set_config('request.jwt.claim.sub', 'd77d5562-ca8d-4fc2-877e-e28c39a05793', true) \gset x_
select now() as inicio_meu_mapa;
\o /dev/null
select public.dfp_prod_meu_mapa('2026-11');
\o
select now() as fim_meu_mapa;
rollback;
