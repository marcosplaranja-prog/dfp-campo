#!/usr/bin/env bash
# Troca o número da versão do app em todos os lugares (obrigatório a cada publicação: é o que faz os
# celulares baixarem os arquivos novos).   Uso: bash scripts/nova-versao.sh 2.1.1
set -euo pipefail
cd "$(dirname "$0")/.."
V="${1:-}"; [[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "uso: bash scripts/nova-versao.sh 2.1.1"; exit 1; }
ATUAL="$(sed -nE "s/^const VERSAO = 'dfp-campo-v([0-9.]+)';/\1/p" app/sw.js)"
sed -i -E "s/^const VERSAO = 'dfp-campo-v[0-9.]+';/const VERSAO = 'dfp-campo-v$V';/" app/sw.js
sed -i -E "s/versao: '[0-9.]+'/versao: '$V'/" app/config.js app/config.exemplo.js app/index.html deploy/app/gerar-config.sh
sed -i -E "s/dfp-campo-app:[0-9.]+/dfp-campo-app:$V/" deploy/docker-compose.dfp.yml
# v2.14: módulos do app carregados sob demanda — o app confere a versão deles ao carregar (index novo nunca usa módulo velho)
sed -i -E "s/^  const VERSAO = '[0-9.]+';/  const VERSAO = '$V';/" app/importador.js app/integracoes.js
echo "ok: versão $ATUAL → $V. Publique de novo (preparar-publicacao.sh ou deploy/atualizar.sh)."
grep -rn "$V" app/sw.js app/config.js app/index.html app/importador.js app/integracoes.js deploy/app/gerar-config.sh deploy/docker-compose.dfp.yml | cut -c1-110
