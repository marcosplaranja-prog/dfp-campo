#!/usr/bin/env bash
# Atualiza as bibliotecas de app/vendor/ a partir do registro npm (o pacote JÁ vem com elas; rode só para trocar versões).
# Depois rode scripts/compilar-css.sh e os testes (tests/e2e). Uso: bash scripts/vendorizar-libs.sh
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
( cd "$TMP" && npm init -y >/dev/null && npm i --silent --no-audit --no-fund \
    @supabase/supabase-js@2.47.10 leaflet@1.9.4 chart.js@4.4.1 lucide@0.460.0 jspdf@2.5.1 \
    qrcode-generator@1.4.4 pdf-lib@1.17.1 tesseract.js@5.1.1 pdfjs-dist@4.10.38 )
N="$TMP/node_modules"; V=app/vendor
mkdir -p "$V/images" "$V/pdfjs"
cp "$N"/@supabase/supabase-js/dist/umd/*.js "$V/"
cp "$N/leaflet/dist/leaflet.js" "$N/leaflet/dist/leaflet.css" "$V/" && cp "$N"/leaflet/dist/images/* "$V/images/"
cp "$N/chart.js/dist/chart.umd.js" "$V/chart.umd.js"
cp "$N/lucide/dist/umd/lucide.min.js" "$N/jspdf/dist/jspdf.umd.min.js" "$N/pdf-lib/dist/pdf-lib.min.js" "$V/"
cp "$N/qrcode-generator/qrcode.js" "$V/qrcode.js"
cp "$N/tesseract.js/dist/tesseract.min.js" "$N/tesseract.js/dist/worker.min.js" "$V/"
cp "$N/pdfjs-dist/build/pdf.min.mjs" "$N/pdfjs-dist/build/pdf.worker.min.mjs" "$V/pdfjs/"
echo "ok: bibliotecas atualizadas em $V. A planilha (SheetJS 0.20.3) é carregada sob demanda de cdn.sheetjs.com (fora do npm)."
node "$(dirname "$0")/gerar-icones.mjs"   # v2.13: pacote de ícones só com os usados (lucide-dfp.js)
echo "Próximos passos: bash scripts/compilar-css.sh && node scripts/gerar-sri.mjs && rode os testes."
