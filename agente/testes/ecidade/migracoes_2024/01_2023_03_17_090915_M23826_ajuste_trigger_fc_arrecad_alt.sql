-- GERADO por extrair_migracoes.py - NÃO EDITAR À MÃO.
-- Fonte: e-Cidade (github.com/DBSeller/ecidade), database/migrations/2023_03_17_090915_M23826_ajuste_trigger_fc_arrecad_alt.php
-- Conteúdo: o SQL enviado ao banco pelo método up(), na ordem de execução.
-- Codificação original LATIN1, convertida para UTF-8.

-- ---- bloco 1 ----

--drop function fc_arrecad_alt();
create or replace function fc_arrecad_alt() returns trigger as 
$$
begin

-- Busca OLD
--  perform *
--     from arrenumcgm
--    where k00_numpre = old.k00_numpre
--      and k00_numcgm = old.k00_numcgm ;
--
--  if found then
--		delete 
--		  from arrenumcgm
--	   where k00_numpre = old.k00_numpre
--       and k00_numcgm = old.k00_numcgm ;
--	end if;
	
--  raise notice 'k00_numpre: % - k00_numcgm: %', new.k00_numpre, new.k00_numcgm;
	
  -- Busca NEW
--  perform distinct arrenumcgm.k00_numpre
--     from arrenumcgm
--	left join arrematric on arrematric.k00_numpre = arrenumcgm.k00_numpre
--	left join arreinscr  on arreinscr.k00_numpre  = arrenumcgm.k00_numpre
--    where arrenumcgm.k00_numpre = new.k00_numpre 
--      and arrenumcgm.k00_numcgm = new.k00_numcgm ;
--					and
--					(arrematric.k00_numpre is null or arreinscr.k00_numpre is null);
--  if not found then
--	  raise notice 'inserindo arrenumcgm - numpre: % - numcgm: %', new.k00_numpre, new.k00_numcgm;
--    insert 
--		into   arrenumcgm (k00_numpre, k00_numcgm)
--	  values (new.k00_numpre, new.k00_numcgm);
--	end if;
  update arrematric set k00_numpre = k00_numpre where k00_numpre = new.k00_numpre;
  update arreinscr set k00_numpre  = k00_numpre where k00_numpre = new.k00_numpre;

  
--  insert into debitos_cache values (NEW.k00_numpre, NEW.k00_numpar, 'arrecad', NEW.xmin, now(), TG_OP); 
  
  
  return new;
       
end;
$$ language 'plpgsql';

insert into public.migrations (migration, batch)
select '2023_03_17_090915_M23826_ajuste_trigger_fc_arrecad_alt', coalesce(max(batch), 0) + 1 from public.migrations
 where not exists (select 1 from public.migrations where migration = '2023_03_17_090915_M23826_ajuste_trigger_fc_arrecad_alt');
