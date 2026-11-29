-- Troca as senhas dos logins de DEMONSTRAÇÃO por senhas aleatórias (a senha padrão está escrita na
-- documentação, então não pode valer num banco acessível pela internet). As senhas aparecem SÓ no resultado
-- desta consulta: copie para um lugar seguro e entregue a cada testador individualmente.
with novas as materialized (
  select u.id, u.email,
         'Dfp-' || substr(encode(extensions.gen_random_bytes(12), 'hex'), 1, 12) || '-' ||
         (floor(random() * 90) + 10)::int::text as senha
    from auth.users u
    join public.dfp_servidores s on lower(s.email) = lower(u.email)
   where s.tenant_id = 'demo'
), trocadas as (
  update auth.users u set encrypted_password = extensions.crypt(n.senha, extensions.gen_salt('bf')), updated_at = now()
    from novas n where u.id = n.id
  returning u.id
)
select n.email as login, n.senha as senha_nova
  from novas n join trocadas t on t.id = n.id
 order by n.email;
