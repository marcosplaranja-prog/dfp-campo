-- =====================================================================
-- DFP Campo v2.11 — provas da entrega e da ciência em imagem
-- As provas fotográficas (via assinada à mão, AR frente/verso, rastreamento, tentativa frustrada, página do Diário Oficial,
-- procuração, documentos do outorgante e do incapaz, ato constitutivo) ficam em {município}/ciencia/ no bucket privado
-- dfp-documentos, que até a v2.10 aceitava só PDF — a foto do celular era recusada pelo Storage na nuvem.
-- O acesso continua o mesmo (pasta do município; leitura pelo dono ou pela chefia; gravação única).
-- =====================================================================
update storage.buckets
   set allowed_mime_types = array['application/pdf', 'image/jpeg', 'image/png', 'image/webp']
 where id = 'dfp-documentos';
