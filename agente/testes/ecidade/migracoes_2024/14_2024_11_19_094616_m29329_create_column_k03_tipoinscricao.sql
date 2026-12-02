-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.
-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/2024_11_19_094616_m29329_create_column_k03_tipoinscricao.php
-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.
-- Codificação original LATIN1, convertida para UTF-8.

-- ---- bloco 1 ----
            ALTER TABLE caixa.numpref ADD COLUMN k03_tipoinscricao smallint;
            COMMENT ON COLUMN caixa.numpref.k03_tipoinscricao IS
            '{
                "descricao": "Vinculo nas procedencias nas inscricoes em cob ou divida",
                "rotulo": "Tipo Inscrição",
                "rotulorel": "Tipo de Inscricao",
                "maiusculo": false,
                "autocompl": false,
                "aceitatipo": 1,
                "tamanho": 10,
                "tipoobj": "text",
                "syscampodef": [
                    {
                    "defcampo": "1",
                    "defdescr": "Cobranca Administrativa"
                    },
                    {
                    "defcampo": "2",
                    "defdescr": "Divida Ativa"
                    }
                ]
            }';

            insert into db_syscampo values(1015684,'k03_tipoinscricao','int4','Vinculo nas procedencias nas inscricoes em cob ou divida','0', 'Tipo Inscrição',10,'t','f','f',1,'text','Tipo Inscrição');
            insert into db_sysarqcamp values(318,1015684,84,0);

insert into public.migrations (migration, batch)
select '2024_11_19_094616_m29329_create_column_k03_tipoinscricao', coalesce(max(batch), 0) + 1 from public.migrations
 where not exists (select 1 from public.migrations where migration = '2024_11_19_094616_m29329_create_column_k03_tipoinscricao');
