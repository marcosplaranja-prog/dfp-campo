\pset pager off
-- V3: emissão de documento oficial (imutável) com payload arbitrário de 8 MB (sem limite de tamanho no servidor)
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
select (public.dfp_reservar_talao('INTIMAÇÃO', 1, 'disp-v3')->'numeros'->0->>'numero') as num \gset
commit;
insert into storage.objects (bucket_id, name, owner_id) values ('dfp-documentos', 'niteroi-rj/v3/' || :'num' || '.pdf', '33333333-3333-3333-3333-333333333333');
begin; set local role authenticated; select set_config('request.jwt.claim.sub','33333333-3333-3333-3333-333333333333',true) \gset x
\set ON_ERROR_STOP 0
select left(public.dfp_emitir_documento(jsonb_build_object(
  'id', 'v3_doc_grande_01', 'tipo', 'INTIMAÇÃO', 'numero_reservado', :'num', 'codigo_verificacao', 'ABCDEFGH23',
  'pdf_path', 'niteroi-rj/v3/' || :'num' || '.pdf', 'hash_pdf_sha256', repeat('a', 64), 'data_fato', current_date - 1,
  'razao', 'Comércio Fictício V3 Ltda', 'endereco', 'Rua Fictícia, 1', 'cnpj', '11.222.333/0001-81', 'sujeito_natureza', 'PJ',
  'fato', 'Ocupação irregular do passeio constatada em diligência fictícia.', 'exigencia', 'Desocupar o passeio público imediatamente.',
  'baseLegal', 'Art. 121 da Lei fictícia', 'sancaoPrevista', 'Art. 122 da Lei fictícia', 'prazo', '10',
  'lixo', repeat('x', 8000000), 'norma_snapshot', jsonb_build_object('lixo', repeat('y', 2000000)),
  'hashes_anexos', (select jsonb_agg(g) from generate_series(1, 100000) g)))::text, 200) as resultado;
select id, pg_column_size(payload) as bytes_payload, pg_column_size(norma_snapshot) as bytes_snapshot, jsonb_array_length(hashes_anexos) as n_hashes_anexos
  from public.dfp_documentos where id = 'v3_doc_grande_01';
rollback;
