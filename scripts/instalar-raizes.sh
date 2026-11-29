#!/usr/bin/env bash
# Gera supabase/functions/_shared/raizes_confianca.ts a partir dos certificados raiz OFICIAIS que você baixou.
#   bash scripts/instalar-raizes.sh ~/Downloads/ICP-Brasilv5.crt ~/Downloads/ICP-Brasilv10.crt ~/Downloads/raiz-govbr.crt
# Confira a impressão digital SHA-256 mostrada com a publicada pelo ITI antes de publicar as funções.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n 2,4p "$0"; exit 1; }
SAIDA=supabase/functions/_shared/raizes_confianca.ts
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
{
  echo "// Gerado por scripts/instalar-raizes.sh em $(date -u +%FT%TZ). Não edite à mão."
  echo "export const RAIZES_CONFIANCA: { nome: string; sha256: string; pem: string }[] = ["
  for f in "$@"; do
    if openssl x509 -in "$f" -noout 2>/dev/null; then fmt=PEM; else fmt=DER; fi
    openssl x509 -inform "$fmt" -in "$f" -out "$TMP"
    ca=$(openssl x509 -in "$TMP" -noout -ext basicConstraints 2>/dev/null | grep -c 'CA:TRUE' || true)
    [ "$ca" = "1" ] || { echo "ERRO: $f não é certificado de autoridade (CA:TRUE)" >&2; exit 1; }
    nome=$(openssl x509 -in "$TMP" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p' | head -1)
    fp=$(openssl x509 -in "$TMP" -noout -fingerprint -sha256 | cut -d= -f2)
    echo "  CONFIRA → $nome  SHA-256 $fp" >&2
    printf '  { nome: %s, sha256: "%s", pem: `%s` },\n' "$(printf '%s' "$nome" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))')" "$fp" "$(cat "$TMP")"
  done
  echo "];"
} > "$SAIDA.novo"
mv "$SAIDA.novo" "$SAIDA"
echo "ok: $SAIDA ($# raiz(es)). Publique de novo a função verificar-assinatura."
