-- Harness de concorrência real (dblink): N sessões distintas, barreira por trava consultiva, cada uma como um usuário (papel authenticated)
create extension if not exists dblink;
create schema if not exists aud;
grant usage on schema aud to authenticated;
create or replace function aud.chamar(p_sql text) returns text language plpgsql as $$
declare r text; st text; msg text;
begin
  perform pg_advisory_xact_lock_shared(4242);          -- barreira: espera a liberação pela sessão coordenadora
  execute p_sql into r;
  return 'OK ' || coalesce(left(r, 1500), '<null>');
exception when others then
  get stacked diagnostics st = returned_sqlstate, msg = message_text;
  return 'ERRO ' || st || ' ' || left(msg, 400);
end $$;
grant execute on function aud.chamar(text) to authenticated;
create or replace function aud.paralelo(p jsonb) returns table(i int, sub text, resultado text, ms numeric) language plpgsql as $$
declare k int; n int := jsonb_array_length(p); c text; t0 timestamptz;
begin
  perform dblink_disconnect(x) from unnest(dblink_get_connections()) x;
  perform pg_advisory_lock(4242);
  for k in 0..n-1 loop
    c := 'w' || k;
    perform dblink_connect(c, format('dbname=%s host=/tmp port=5433 user=postgres', current_database()));
    perform dblink_exec(c, 'set timezone = ''America/Sao_Paulo''');
    perform dblink_exec(c, 'set role authenticated');
    perform dblink_exec(c, format('set request.jwt.claim.sub = %L', p->k->>'sub'));
    perform dblink_send_query(c, format('select aud.chamar(%L)', p->k->>'sql'));
  end loop;
  perform pg_sleep(0.3);
  t0 := clock_timestamp();
  perform pg_advisory_unlock(4242);
  for k in 0..n-1 loop
    c := 'w' || k;
    i := k; sub := p->k->>'sub';
    select r into resultado from dblink_get_result(c) as t(r text);
    ms := round(extract(epoch from clock_timestamp() - t0) * 1000, 1);
    perform dblink_get_result(c);  -- consome o fim
    perform dblink_disconnect(c);
    return next;
  end loop;
end $$;
