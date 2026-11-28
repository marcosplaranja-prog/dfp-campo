#!/usr/bin/env bash
# Baixa as bibliotecas para app/vendor/. O pacote já vem com elas (v2.1); rode de novo só para ATUALIZAR versões.
# O app carrega tudo do próprio domínio: funciona na intranet da prefeitura, offline e sem terceiros (LGPD/CSP).
# Uso (máquina com internet): bash scripts/vendorizar-libs.sh   — depois: node scripts/gerar-sri.mjs
set -euo pipefail
cd "$(dirname "$0")/../app"
mkdir -p vendor/pdfjs vendor/images
baixar() { echo "→ $2"; curl -fsSL "$1" -o "vendor/$2"; }
baixar https://cdn.tailwindcss.com/3.4.17 tailwind-play-3.4.17.js
baixar https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.47.10/dist/umd/supabase.min.js supabase.min.js
baixar https://unpkg.com/leaflet@1.9.4/dist/leaflet.js leaflet.js
baixar https://unpkg.com/leaflet@1.9.4/dist/leaflet.css leaflet.css
for img in marker-icon.png marker-icon-2x.png marker-shadow.png layers.png layers-2x.png; do
  baixar "https://unpkg.com/leaflet@1.9.4/dist/images/$img" "images/$img"
done
baixar https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js chart.umd.min.js
baixar https://unpkg.com/lucide@0.460.0/dist/umd/lucide.min.js lucide.min.js
baixar https://cdn.jsdelivr.net/npm/jspdf@2.5.1/dist/jspdf.umd.min.js jspdf.umd.min.js
baixar https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.min.js qrcode.min.js
baixar https://cdn.jsdelivr.net/npm/pdf-lib@1.17.1/dist/pdf-lib.min.js pdf-lib.min.js
baixar https://cdn.sheetjs.com/xlsx-0.20.3/package/dist/xlsx.full.min.js xlsx.full.min.js
baixar https://cdn.jsdelivr.net/npm/tesseract.js@5.1.1/dist/tesseract.min.js tesseract.min.js
baixar https://cdn.jsdelivr.net/npm/pdfjs-dist@4.10.38/build/pdf.min.mjs pdfjs/pdf.min.mjs
baixar https://cdn.jsdelivr.net/npm/pdfjs-dist@4.10.38/build/pdf.worker.min.mjs pdfjs/pdf.worker.min.mjs
echo "ok: bibliotecas em app/vendor/ (o Tesseract ainda busca o modelo de idioma 'por' no CDN dele quando o OCR é usado)."
