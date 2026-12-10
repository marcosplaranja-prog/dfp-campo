-- =====================================================================
-- 2.14.4 — FOTOS E DOCUMENTOS DA FICHA: SÓ QUEM PODE GRAVAR A FICHA ENVIA PARA A PASTA DELA
-- =====================================================================
-- 2ª revisão de segurança da Fase 0.6, item 1 (médio). Até a 2.14.3, a política dfp_storage_insert deixava QUALQUER servidor do
-- município gravar em qualquer caminho do município no bucket dfp-evidencias. As evidências ficam em
-- <município>/<ficha>/<sha256>.<ext> e o arquivo não é sobrescrito; então alguém de dentro podia ocupar ANTES o caminho de uma foto
-- ainda não enviada (o app, vendo "já existe", passava a apontar para o arquivo dele).
-- Agora, em dfp-evidencias, a pasta da ficha só recebe arquivo de quem pode gravar a ficha — a mesma regra do UPDATE de
-- dfp_demandas (diretor/admin; coordenador da coordenação da ficha ou que a criou; o fiscal da ficha). Ficha que ainda não existe
-- no servidor (ficha nova: as fotos sobem antes da ficha) continua aceita para quem está no município; ficha de outro município, não.
-- O app 2.14.4 também confere o SHA-256 de cada evidência baixada e descarta o que não bate (as duas partes da correção).
-- dfp-documentos não muda.
-- Não depende da assinatura do relatório (0.6) nem das correções da 0.5. Idempotente (reaplicar é seguro).
--
-- Reversão (volta à regra da 2.14.3):
--   drop policy if exists dfp_storage_insert on storage.objects;
--   create policy dfp_storage_insert on storage.objects for insert to authenticated with check (
--     bucket_id in ('dfp-documentos', 'dfp-evidencias') and (storage.foldername(name))[1] = (select app.tenant_atual()));
--   drop function if exists app.pode_gravar_evidencia(text);

create or replace function app.pode_gravar_evidencia(p_name text) returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare v_pasta text[] := storage.foldername(p_name); v_tenant text := app.tenant_atual(); v_eu text := app.servidor_id_atual();
        d public.dfp_demandas;
begin
  if v_tenant is null or v_eu is null or coalesce(array_length(v_pasta, 1), 0) < 2 or v_pasta[1] is distinct from v_tenant
     or coalesce(v_pasta[2], '') = '' then
    return false;
  end if;
  -- sem RLS (security definer): a ficha existe mesmo quando a pessoa não a vê — e aí ela NÃO pode gravar na pasta
  select * into d from public.dfp_demandas x where x.id = v_pasta[2];
  if d.id is null then return true; end if;   -- ficha nova, ainda não enviada: as fotos sobem antes dela
  if d.tenant_id is distinct from v_tenant then return false; end if;
  return app.eh_gestor_geral()
      or (app.papel_atual() = 'coordenador' and (d.coordenacao = app.coord_atual() or d.criado_por = v_eu))
      or d.fiscal_id = v_eu;
end $$;
revoke all on function app.pode_gravar_evidencia(text) from public, anon;
grant execute on function app.pode_gravar_evidencia(text) to authenticated;

drop policy if exists dfp_storage_insert on storage.objects;
create policy dfp_storage_insert on storage.objects for insert to authenticated with check (
  bucket_id in ('dfp-documentos', 'dfp-evidencias')
  and (storage.foldername(name))[1] = (select app.tenant_atual())
  and (bucket_id <> 'dfp-evidencias' or app.pode_gravar_evidencia(name)));
