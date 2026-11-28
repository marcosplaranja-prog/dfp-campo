#!/usr/bin/env bash
# Compila o CSS do Tailwind a partir das classes usadas no app (substitui o "Tailwind Play CDN", que não é para produção).
# Rode sempre que alterar classes no index.html:   bash scripts/compilar-css.sh
set -euo pipefail
cd "$(dirname "$0")/.."
npx -y tailwindcss@3.4.17 -c app/estilos/tailwind.config.cjs -i app/estilos/tailwind.entrada.css -o app/vendor/tailwind.css --minify
echo "ok: app/vendor/tailwind.css"
