#!/usr/bin/env bash
# Baixa as bibliotecas para app/vendor/ — o app passa a carregar tudo do domínio oficial
# (sem terceiros em tempo de execução: melhor para LGPD, CSP e uso offline).
# Uso (máquina com internet): bash scripts/vendorizar-libs.sh
set -euo pipefail
cd "$(dirname "$0")/../app"
mkdir -p vendor/pdfjs
baixar() { echo "→ $2"; curl -fsSL "$1" -o "vendor/$2"; }
baixar https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.47.10/dist/umd/supabase.min.js supabase.min.js
baixar https://unpkg.com/leaflet@1.9.4/dist/leaflet.js leaflet.js
baixar https://unpkg.com/leaflet@1.9.4/dist/leaflet.css leaflet.css
baixar https://cdn.jsdelivr.net/npm/chart.js@4.4.1/dist/chart.umd.min.js chart.umd.min.js
baixar https://unpkg.com/lucide@0.460.0/dist/umd/lucide.min.js lucide.min.js
baixar https://cdn.jsdelivr.net/npm/jspdf@2.5.1/dist/jspdf.umd.min.js jspdf.umd.min.js
baixar https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.min.js qrcode.min.js
baixar https://cdn.jsdelivr.net/npm/pdf-lib@1.17.1/dist/pdf-lib.min.js pdf-lib.min.js
baixar https://cdn.sheetjs.com/xlsx-0.20.3/package/dist/xlsx.full.min.js xlsx.full.min.js
baixar https://cdn.jsdelivr.net/npm/tesseract.js@5.1.1/dist/tesseract.min.js tesseract.min.js
baixar https://cdn.jsdelivr.net/npm/pdfjs-dist@4.10.38/build/pdf.min.mjs pdfjs/pdf.min.mjs
baixar https://cdn.jsdelivr.net/npm/pdfjs-dist@4.10.38/build/pdf.worker.min.mjs pdfjs/pdf.worker.min.mjs
cat <<'MSG'

Pronto. Agora, no config.js, aponte as bibliotecas sob demanda para o próprio domínio:
  libs: { pdflib: 'vendor/pdf-lib.min.js', xlsx: 'vendor/xlsx.full.min.js',
          tesseract: 'vendor/tesseract.min.js', pdfjsBase: 'vendor/pdfjs/' }
e troque no index.html os <script src="https://..."> fixos pelos arquivos de vendor/.
(O Tesseract ainda baixa o modelo de idioma "por" do CDN dele; para 100% local, ver docs/IMPLANTACAO.md.)
MSG
