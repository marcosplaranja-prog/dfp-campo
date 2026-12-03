#!/usr/bin/env bash
# Gera a pasta do app PRONTA para publicar (Cloudflare Pages, Netlify ou qualquer servidor web estático),
# com config.js e cabeçalhos de segurança (_headers) já preenchidos para o ambiente.
#
#   bash scripts/preparar-publicacao.sh \
#     --nome dfp-demo --url https://xxxx.supabase.co --chave sb_publishable_... \
#     --ambiente demonstracao --municipio demo [--dominio-email prefeitura.gov.br] [--validacao https://dfp.prefeitura.gov.br/]
#     [--suporte https://… (página do chatbot de suporte, aparece na tela de login)]
#
# Resultado: build/publicar/<nome>/ (arraste esta pasta no painel) e build/publicar/<nome>.zip
set -euo pipefail
cd "$(dirname "$0")/.."
NOME=""; URL=""; CHAVE=""; AMB="producao"; MUN=""; DOM=""; VAL=""; SUPORTE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --nome) NOME="$2"; shift 2;; --url) URL="${2%/}"; shift 2;; --chave) CHAVE="$2"; shift 2;;
    --ambiente) AMB="$2"; shift 2;; --municipio) MUN="$2"; shift 2;; --dominio-email) DOM="$2"; shift 2;;
    --validacao) VAL="$2"; shift 2;; --suporte) SUPORTE="$2"; shift 2;; *) sed -n '2,10p' "$0"; exit 1;;
  esac
done
[ -n "$NOME" ] && [ -n "$URL" ] && [ -n "$CHAVE" ] && [ -n "$MUN" ] || { sed -n '2,10p' "$0"; exit 1; }
case "$URL" in https://*) ;; *) echo "ERRO: --url precisa ser https://"; exit 1;; esac
case "$SUPORTE" in ""|https://*) ;; *) echo "ERRO: --suporte precisa ser https://"; exit 1;; esac
case "$CHAVE" in *service_role*|sb_secret_*) echo "ERRO: use a chave PÚBLICA (publishable/anon), nunca a secreta"; exit 1;; esac
case "$AMB" in producao|homologacao|demonstracao) ;; *) echo "ERRO: --ambiente producao|homologacao|demonstracao"; exit 1;; esac
if [ "$MUN" = demo ] && [ "$AMB" = producao ]; then echo "ERRO: município de demonstração não vai para produção"; exit 1; fi
HOST="$(printf '%s' "$URL" | sed -E 's#^https://##; s#/.*$##')"
OUT="build/publicar/$NOME"; rm -rf "$OUT"; mkdir -p "$OUT"
node scripts/gerar-icones.mjs --conferir >/dev/null || { echo "ERRO: ícones desatualizados — rode: node scripts/gerar-icones.mjs"; exit 1; }
# v2.13.1: "sempre que atualizar, mostrar o que mudou" — sem a entrada da versão em app/novidades.json, não publica
node scripts/conferir-novidades.mjs || { echo "ERRO: novidades ou número da versão incompletos (veja a mensagem acima: app/novidades.json ou bash scripts/nova-versao.sh)"; exit 1; }
# v2.14 (pedido do lote F): o agente do município (agente/) é publicado junto — os testes dele precisam passar antes de publicar
# (sem as variáveis DFP_AGENTE_TESTE_*, os testes de integração com banco ficam de fora e rodam os de unidade)
DENO_BIN="${DENO:-$(command -v deno || true)}"
[ -n "$DENO_BIN" ] || { echo "ERRO: os testes do agente precisam do Deno 2 (https://deno.land) — instale ou informe DENO=/caminho/do/deno"; exit 1; }
case "$DENO_BIN" in /*) ;; */*) DENO_BIN="$PWD/$DENO_BIN";; esac   # caminho relativo (DENO=./deno) continua valendo dentro de agente/
( cd agente && "$DENO_BIN" task testar ) || { echo "ERRO: testes do agente do município falharam — rode: (cd agente && deno task testar)"; exit 1; }
cp -a app/. "$OUT/"; rm -rf "$OUT/estilos" "$OUT/config.exemplo.js"
rm -f "$OUT/vendor/lucide.min.js"   # v2.13: o app usa lucide-dfp.js (só os ícones usados); o pacote completo fica só no repositório (fonte)
BRASAO=""; [ -f "app/municipios/$MUN/brasao.png" ] && BRASAO="municipios/$MUN/brasao.png"
BASE=""; [ -f "app/municipios/$MUN/base-juridica.json" ] && BASE="municipios/$MUN/base-juridica.json"   # sem pacote: vale o cadastro do município (tenants.settings)
VERSAO="$(sed -nE "s/^const VERSAO = 'dfp-campo-v([0-9.]+)';/\1/p" app/sw.js)"
# v2.14 (revisão): integridade (SRI) dos módulos do app carregados sob demanda — o navegador recusa arquivo diferente do publicado
sri() { node -e "process.stdout.write('sha384-' + require('crypto').createHash('sha384').update(require('fs').readFileSync(process.argv[1])).digest('base64'))" "$1"; }
SRI_IMP="$(sri "$OUT/importador.js")"; SRI_INT="$(sri "$OUT/integracoes.js")"
cat > "$OUT/config.js" <<CFG
/* Gerado por scripts/preparar-publicacao.sh em $(date -u +%FT%TZ) — publicação "$NOME". */
window.DFP_CONFIG = {
  supabaseUrl: '$URL',
  supabaseAnonKey: '$CHAVE',
  ambiente: '$AMB',
  tenantPadrao: '$MUN',
  dominioEmail: '$DOM',
  validacaoBaseUrl: '$VAL',
  baseJuridicaUrl: '$BASE',
  municipio: { identidade: { brasao_url: '$BRASAO' } },
  suporteChatUrl: '$SUPORTE',
  iaAudio: false,
  versao: '$VERSAO',
  libs: {},
  sri: { importador: '$SRI_IMP', integracoes: '$SRI_INT' }
};
CFG
sed -i "s#SEU-PROJETO.supabase.co#$HOST#g" "$OUT/_headers"
grep -q "SEU-PROJETO" "$OUT/_headers" && { echo "ERRO: _headers ainda tem SEU-PROJETO"; exit 1; }
( cd build/publicar && rm -f "$NOME.zip" && zip -qr "$NOME.zip" "$NOME" )
echo "ok: $OUT  (versão $VERSAO, ambiente $AMB, município $MUN, API $HOST)"
echo "    zip: build/publicar/$NOME.zip"
