-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.
-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/2023_05_08_162328_M24377_ajuste_cgmendereco.php
-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.
-- Codificação original LATIN1, convertida para UTF-8.

-- ---- bloco 1 ----

           set work_mem = '4GB';

           select fc_putsession('__disable_audit__', 'true');
           select fc_putsession('__disable_audit_protocolo_cgmfisico__', 'true');

           update cgm set z01_nome = z01_nome
              where z01_numcgm in (select z01_numcgm
                                   from cgm left join cgmendereco on z07_numcgm = z01_numcgm
                                                                 and z07_tipo = 'P'
                                   where z07_tipo is null);

insert into public.migrations (migration, batch)
select '2023_05_08_162328_M24377_ajuste_cgmendereco', coalesce(max(batch), 0) + 1 from public.migrations
 where not exists (select 1 from public.migrations where migration = '2023_05_08_162328_M24377_ajuste_cgmendereco');
