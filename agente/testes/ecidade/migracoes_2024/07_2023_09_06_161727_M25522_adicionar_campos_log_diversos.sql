-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.
-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/2023_09_06_161727_M25522_adicionar_campos_log_diversos.php
-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.
-- Codificação original LATIN1, convertida para UTF-8.

-- ---- bloco 1 ----
        insert into db_syscampo values(1015381,'dv05_depto','int4','Departamento do usuário que realizou a inclusão','0', 'Departamento',10,'f','f','f',1,'text','Departamento');
        insert into db_syscampo values(1015380,'dv05_login','int4','Usuário que realizou a inclusão','0', 'Usuário',10,'f','f','f',1,'text','Usuário');
        insert into db_sysarqcamp values(372,1015380,16,0);
        insert into db_sysarqcamp values(372,1015381,17,0);
        insert into db_sysforkey values(372,1015380,1,109,0);
        insert into db_sysforkey values(372,1015381,1,154,0);

-- ---- bloco 2 ----
        alter table diversos add column dv05_login integer;
        alter table diversos add column dv05_depto integer;
        alter table diversos add constraint diversos_db_usuarios_fk foreign key (dv05_login) references db_usuarios(id_usuario);
        alter table diversos add constraint diversos_db_depart_fk foreign key (dv05_depto) references db_depart(coddepto);

insert into public.migrations (migration, batch)
select '2023_09_06_161727_M25522_adicionar_campos_log_diversos', coalesce(max(batch), 0) + 1 from public.migrations
 where not exists (select 1 from public.migrations where migration = '2023_09_06_161727_M25522_adicionar_campos_log_diversos');
