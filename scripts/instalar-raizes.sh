#!/usr/bin/env bash
# Gera supabase/functions/_shared/raizes_confianca.ts a partir dos certificados raiz OFICIAIS que você baixou.
#   bash scripts/instalar-raizes.sh --familia ICP ~/Downloads/ICP-Brasilv5.crt ~/Downloads/ICP-Brasilv10.crt --familia GOVBR ~/Downloads/raiz-govbr.crt
# --familia vale para os arquivos seguintes: ICP (ICP-Brasil → assinatura qualificada Q3) ou GOVBR (gov.br → avançada A2).
# Sem --familia, deduz pelo nome (contém "Governo Federal" → GOVBR; demais → ICP). Confira a impressão digital SHA-256
# mostrada com a publicada pelo ITI antes de publicar as funções.
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 1 ] || { sed -n 2,6p "$0"; exit 1; }
SAIDA=supabase/functions/_shared/raizes_confianca.ts
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
FAMILIA=""
N=0
{
  echo "// Gerado por scripts/instalar-raizes.sh em $(date -u +%FT%TZ). Não edite à mão."
  echo "// familia: ICP = ICP-Brasil (assinatura qualificada Q3); GOVBR = gov.br (assinatura avançada A2)."
  echo "export const RAIZES_CONFIANCA: { nome: string; sha256: string; familia: \"ICP\" | \"GOVBR\"; pem: string }[] = ["
  while [ $# -gt 0 ]; do
    if [ "$1" = "--familia" ]; then
      [ $# -ge 2 ] || { echo "ERRO: --familia sem valor (ICP ou GOVBR)" >&2; exit 1; }
      FAMILIA=$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')
      case "$FAMILIA" in ICP|GOVBR) ;; *) echo "ERRO: família inválida: $2 (use ICP ou GOVBR)" >&2; exit 1 ;; esac
      shift 2; continue
    fi
    f="$1"; shift
    if openssl x509 -in "$f" -noout 2>/dev/null; then fmt=PEM; else fmt=DER; fi
    openssl x509 -inform "$fmt" -in "$f" -out "$TMP"
    ca=$(openssl x509 -in "$TMP" -noout -ext basicConstraints 2>/dev/null | grep -c 'CA:TRUE' || true)
    [ "$ca" = "1" ] || { echo "ERRO: $f não é certificado de autoridade (CA:TRUE)" >&2; exit 1; }
    nome=$(openssl x509 -in "$TMP" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p' | head -1)
    fp=$(openssl x509 -in "$TMP" -noout -fingerprint -sha256 | cut -d= -f2)
    fam="$FAMILIA"
    if [ -z "$fam" ]; then
      if printf '%s' "$nome" | grep -qi 'governo federal'; then fam=GOVBR; else fam=ICP; fi
    fi
    echo "  CONFIRA → [$fam] $nome  SHA-256 $fp" >&2
    printf '  { nome: %s, sha256: "%s", familia: "%s", pem: `%s` },\n' "$(printf '%s' "$nome" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))')" "$fp" "$fam" "$(cat "$TMP")"
    N=$((N + 1))
  done
  echo "];"
} > "$SAIDA.novo"
[ "$N" -ge 1 ] || { rm -f "$SAIDA.novo"; echo "ERRO: nenhum certificado informado" >&2; exit 1; }
mv "$SAIDA.novo" "$SAIDA"
echo "ok: $SAIDA ($N raiz(es)). Publique de novo as funções verificar-assinatura e confirmar-recebimento."
