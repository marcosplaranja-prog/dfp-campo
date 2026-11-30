#!/bin/sh
# Gera /usr/share/nginx/html/config.js a partir das variáveis do contêiner (roda a cada start do nginx).
set -eu
: "${DFP_URL_API:?defina DFP_URL_API}"; : "${DFP_CHAVE_PUBLICA:?defina DFP_CHAVE_PUBLICA}"; : "${DFP_MUNICIPIO:?defina DFP_MUNICIPIO}"
esc() { printf '%s' "$1" | sed "s/\\\\/\\\\\\\\/g; s/'/\\\\'/g"; }
URL_APP="${DFP_URL_APP:-}"
[ -n "$URL_APP" ] && URL_APP="${URL_APP%/}/"
BRASAO=""
[ -f "/usr/share/nginx/html/municipios/${DFP_MUNICIPIO}/brasao.png" ] && BRASAO="municipios/${DFP_MUNICIPIO}/brasao.png"
BASE=""   # sem pacote do município: vale o cadastro (tenants.settings.base_juridica_url)
[ -f "/usr/share/nginx/html/municipios/${DFP_MUNICIPIO}/base-juridica.json" ] && BASE="municipios/${DFP_MUNICIPIO}/base-juridica.json"
cat > /usr/share/nginx/html/config.js <<CFG
/* GERADO no start do contêiner (deploy/app/gerar-config.sh) — não edite aqui; edite deploy/.env */
window.DFP_CONFIG = {
  supabaseUrl: '$(esc "${DFP_URL_API%/}")',
  supabaseAnonKey: '$(esc "$DFP_CHAVE_PUBLICA")',
  ambiente: '$(esc "${DFP_AMBIENTE:-producao}")',
  tenantPadrao: '$(esc "$DFP_MUNICIPIO")',
  dominioEmail: '$(esc "${DFP_DOMINIO_EMAIL:-}")',
  validacaoBaseUrl: '$(esc "$URL_APP")',
  baseJuridicaUrl: '$(esc "$BASE")',
  municipio: { identidade: { brasao_url: '$(esc "$BRASAO")' } },
  suporteChatUrl: '$(esc "${DFP_SUPORTE_CHAT_URL:-}")',
  iaAudio: $( [ "${DFP_IA_AUDIO:-nao}" = sim ] && echo true || echo false ),
  versao: '2.11.0',
  libs: {},
  sri: {}
};
CFG
echo "dfp: config.js gerado (município ${DFP_MUNICIPIO}, ambiente ${DFP_AMBIENTE:-producao})"
