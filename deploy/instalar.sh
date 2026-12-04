#!/usr/bin/env bash
# =====================================================================
# DFP Campo — instalação no SERVIDOR PRÓPRIO da prefeitura (Linux + Docker)
#   1) cp deploy/.env.exemplo deploy/.env   e preencha
#   2) bash deploy/instalar.sh
# Pode rodar de novo (idempotente): reaplica configuração, funções e o esquema do banco.
# Guia completo: docs/INSTALACAO-SERVIDOR-PROPRIO.md
# =====================================================================
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
RAIZ="$(dirname "$AQUI")"
SB="$AQUI/supabase"                      # cópia do kit oficial do Supabase auto-hospedado
msg() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
erro() { printf '\033[1;31mERRO: %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 0. pré-requisitos e .env
command -v docker >/dev/null || erro "Docker não encontrado. Instale o Docker Engine + plugin compose (docs/INSTALACAO-SERVIDOR-PROPRIO.md §1)."
docker compose version >/dev/null 2>&1 || erro "Plugin 'docker compose' não encontrado."
command -v git >/dev/null || erro "git não encontrado."
command -v openssl >/dev/null || erro "openssl não encontrado."
[ -f "$AQUI/.env" ] || { cp "$AQUI/.env.exemplo" "$AQUI/.env"; chmod 600 "$AQUI/.env"; erro "Criei deploy/.env a partir do modelo. Preencha-o e rode de novo."; }
set -a; . "$AQUI/.env"; set +a
for v in DFP_MUNICIPIO DFP_URL_APP DFP_URL_API; do [ -n "${!v:-}" ] || erro "Preencha $v em deploy/.env"; done
if [ "${DFP_DEMO:-nao}" = "sim" ]; then
  [ "${DFP_AMBIENTE:-}" != "producao" ] || erro "DFP_DEMO=sim não pode ser usado com DFP_AMBIENTE=producao."
  DFP_MUNICIPIO=demo
else
  [ -f "$RAIZ/supabase/municipios/$DFP_MUNICIPIO.sql" ] || erro "Não existe supabase/municipios/$DFP_MUNICIPIO.sql (crie a partir de _modelo.sql)."
fi
if [ "${DFP_AMBIENTE:-producao}" = "producao" ]; then
  [ "${SMTP_PASS:-}" != "troque-esta-senha" ] || erro "Configure o SMTP real em deploy/.env (produção)."
  case "${DFP_URL_APP}${DFP_URL_API}" in *http://*) erro "Em produção, DFP_URL_APP e DFP_URL_API precisam ser https://";; esac
fi
host_de() { printf '%s' "$1" | sed -E 's#^[a-z]+://##; s#/.*$##; s#:.*$##'; }
DFP_DOMINIO_APP="$(host_de "$DFP_URL_APP")"; DFP_DOMINIO_API="$(host_de "$DFP_URL_API")"

# ---------------------------------------------------------------- 1. kit oficial do Supabase (versão fixada)
REF="${SUPABASE_SELFHOST_REF:-self-hosted/v0.8.5}"
if [ ! -f "$SB/docker-compose.yml" ]; then
  msg "Baixando o kit oficial do Supabase auto-hospedado ($REF)"
  tmp="$(mktemp -d)"
  git clone -q --depth 1 --branch "$REF" --filter=blob:none --sparse https://github.com/supabase/supabase.git "$tmp/sb"
  git -C "$tmp/sb" sparse-checkout set docker
  mkdir -p "$SB" && cp -a "$tmp/sb/docker/." "$SB/" && rm -rf "$tmp"
  echo "$REF" > "$SB/.dfp-supabase-ref"
fi

# ---------------------------------------------------------------- 2. segredos (gerados uma única vez)
cd "$SB"
if [ ! -f .env ]; then
  msg "Gerando segredos (JWT, chaves, senhas do banco e do painel)"
  cp .env.example .env
  sh utils/generate-keys.sh --update-env >/dev/null
  chmod 600 .env
fi
set_env() {  # set_env CHAVE VALOR  — grava/atualiza no deploy/supabase/.env
  local k="$1" v="$2" tmpf; tmpf="$(mktemp)"
  if grep -q "^${k}=" .env; then
    K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]; v=ENVIRON["V"]} index($0, k "=")==1 {print k "=" v; next} {print}' .env > "$tmpf" && cat "$tmpf" > .env
  else
    printf '%s=%s\n' "$k" "$v" >> .env
  fi
  rm -f "$tmpf"
}
get_env() { grep -E "^$1=" .env | tail -1 | cut -d= -f2-; }
if [ "$(get_env DASHBOARD_PASSWORD)" = "this_password_is_insecure_and_should_be_updated" ]; then set_env DASHBOARD_PASSWORD "$(openssl rand -hex 16)"; fi
[ -n "$(get_env DFP_CRON_SECRET)" ] || set_env DFP_CRON_SECRET "$(openssl rand -hex 32)"
set_env DASHBOARD_USERNAME dfp-admin
set_env SITE_URL "${DFP_URL_APP%/}/"
set_env ADDITIONAL_REDIRECT_URLS "${DFP_URL_APP%/}/"
set_env SUPABASE_PUBLIC_URL "${DFP_URL_API%/}"
set_env API_EXTERNAL_URL "${DFP_URL_API%/}/auth/v1"
set_env ENABLE_EMAIL_SIGNUP true
set_env ENABLE_EMAIL_AUTOCONFIRM false
set_env ENABLE_PHONE_SIGNUP false
set_env ENABLE_ANONYMOUS_USERS false
set_env DISABLE_SIGNUP false            # o 1º acesso cria o usuário; o gatilho do banco recusa e-mail não cadastrado
set_env JWT_EXPIRY 3600
set_env FUNCTIONS_VERIFY_JWT false      # ler-documento valida o usuário por conta própria; as outras são públicas/segredo
for k in SMTP_HOST SMTP_PORT SMTP_USER SMTP_PASS SMTP_ADMIN_EMAIL SMTP_SENDER_NAME \
         DFP_AMBIENTE DFP_URL_APP DFP_URL_API DFP_DOMINIO_EMAIL DFP_IA_PROVEDOR ANTHROPIC_API_KEY ANTHROPIC_MODEL ANTHROPIC_EFFORT GEMINI_API_KEY GEMINI_MODEL \
         DFP_EMAIL_PROVEDOR RESEND_API_KEY DFP_EMAIL_FROM DFP_EMAIL_SANDBOX_PARA DFP_IP_CABECALHO DFP_EMAIL_CERTIFICADO \
         RESEND_WEBHOOK_SECRET DFP_ASSINATURA_EXIGIR_CADEIA DFP_ASSINATURA_EXIGIR_ORIGINAL DFP_IA_AUDIO \
         DFP_SEI_SEGREDO DFP_SEI_LEGADO_ATE DFP_WEBHOOK_REDE_INTERNA; do
  set_env "$k" "${!k:-}"
done
set_env DFP_MUNICIPIO "$DFP_MUNICIPIO"
set_env DFP_DOMINIO_APP "$DFP_DOMINIO_APP"
set_env DFP_DOMINIO_API "$DFP_DOMINIO_API"
set_env COMPOSE_FILE "docker-compose.yml:../docker-compose.dfp.yml"
if [ "${DFP_HTTPS:-externo}" = "caddy" ]; then set_env COMPOSE_PROFILES https; else set_env COMPOSE_PROFILES ""; fi

# ---------------------------------------------------------------- 3. Edge Functions do DFP
msg "Copiando as Edge Functions do DFP"
# todas as pastas de supabase/functions (como o atualizar.sh): uma lista fixa deixava funções novas de fora da instalação
# nova (ex.: sei-direto) até o primeiro atualizar.sh. "main" e "hello" são do kit do Supabase e ficam como estão.
for d in "$RAIZ"/supabase/functions/*/; do
  f="$(basename "$d")"
  case "$f" in main|hello) continue ;; esac
  rm -rf "volumes/functions/$f"; cp -a "$RAIZ/supabase/functions/$f" "volumes/functions/$f"
done

# ---------------------------------------------------------------- 4. subir os serviços
msg "Baixando imagens e iniciando os serviços (pode levar alguns minutos na 1ª vez)"
if [ "${DFP_SEM_PULL:-nao}" = "sim" ]; then
  echo "DFP_SEM_PULL=sim: usando as imagens já carregadas neste servidor (docker load) — nada é baixado."
else
  docker compose pull --quiet --ignore-buildable
fi
docker compose build app
docker compose up -d --pull never
printf 'Aguardando o banco'
for i in $(seq 1 90); do
  if docker compose exec -T db pg_isready -U postgres -h localhost >/dev/null 2>&1; then break; fi
  printf '.'; sleep 2
  [ "$i" -lt 90 ] || erro "o banco não respondeu em 3 minutos (veja: docker compose -f deploy/supabase/docker-compose.yml logs db)"
done
echo
printf 'Aguardando o Auth e o Storage criarem seus esquemas'
for i in $(seq 1 90); do
  ok=$(docker compose exec -T db psql -U postgres -d postgres -tAc "select (to_regclass('auth.users') is not null and to_regclass('storage.buckets') is not null)::int" 2>/dev/null || echo 0)
  [ "$ok" = "1" ] && break
  printf '.'; sleep 2
  [ "$i" -lt 90 ] || erro "auth.users/storage.buckets não apareceram (veja os logs de auth e storage)"
done
echo

# ---------------------------------------------------------------- 5. esquema do banco + município
psql_db() { docker compose exec -T -e PGOPTIONS="-c client_min_messages=warning" db psql -v ON_ERROR_STOP=1 -q -U postgres -d postgres "$@"; }
msg "Aplicando o esquema-base do DFP"
psql_db -c "create table if not exists public.dfp_migracoes_aplicadas (arquivo text primary key, aplicado_em timestamptz not null default now());
            revoke all on public.dfp_migracoes_aplicadas from anon, authenticated;"
for f in "$RAIZ"/supabase/migrations/*.sql; do
  nome="$(basename "$f")"
  psql_db < "$f"
  psql_db -c "insert into public.dfp_migracoes_aplicadas (arquivo) values ('$nome') on conflict do nothing;"
  echo "  ✓ $nome"
done
if [ "${DFP_DEMO:-nao}" = "sim" ]; then
  msg "Carregando o MUNICÍPIO DE DEMONSTRAÇÃO (dados fictícios)"
  psql_db < "$RAIZ/supabase/seed.sql"
else
  msg "Carregando o município: $DFP_MUNICIPIO"
  psql_db < "$RAIZ/supabase/municipios/$DFP_MUNICIPIO.sql"
fi
psql_db -c "update public.dfp_tenants set validation_base_url = '${DFP_URL_APP%/}/' where id = '$DFP_MUNICIPIO' and '${DFP_URL_APP}' like 'https://%';"
psql_db -c "notify pgrst, 'reload schema';"
docker compose restart app >/dev/null

# ---------------------------------------------------------------- 5b. agendamento BÁSICO (toda instalação)
# 2.14.1: o expurgo diário da telemetria de erros do app (retenção LGPD de 90 dias) vai para o crontab de quem roda este
# script (o mesmo usuário que roda o Docker). Idempotente: só mexe na linha do DFP (marcador "# dfp:expurgo-erros" no fim, ou a
# linha que a versão anterior instalava), guarda antes uma cópia do crontab em deploy/backups/ (600) e não instala se o banco já
# tem o job no pg_cron; se não conseguir ler o crontab, não mexe nele e avisa (abaixo). Os demais agendamentos (webhooks, leis,
# integração) continuam opcionais (§9). Se ele falhar, a instalação CONTINUA (não fica pela metade) e o AVISO é repetido no fim do
# resumo, a última coisa impressa (reconferência 4, I10 — no meio da saída ele se perdia).
msg "Agendamento básico (expurgo diário da telemetria de erros)"
AVISO_BASICO=""
bash "$AQUI/agendar-webhooks.sh" basico || { AVISO_BASICO="AVISO: o expurgo diário da telemetria de erros (LGPD, 90 dias) NÃO foi agendado — veja o motivo acima e agende à mão: bash deploy/agendar-webhooks.sh (mostra a linha \"expurgo-erros\" para o crontab -e)"; echo "  $AVISO_BASICO"; }

# ---------------------------------------------------------------- 6. resumo
admins=$(docker compose exec -T db psql -U postgres -d postgres -tAc "select count(*) from public.dfp_servidores where tenant_id = '$DFP_MUNICIPIO' and role = 'admin' and ativo")
msg "Instalação concluída"
cat <<FIM
  App ............ ${DFP_URL_APP}   (porta local 8080)
  API ............ ${DFP_URL_API}   (porta local 8000)
  Município ...... ${DFP_MUNICIPIO}   · ambiente ${DFP_AMBIENTE:-producao}
  HTTPS .......... ${DFP_HTTPS:-externo}$( [ "${DFP_HTTPS:-externo}" = externo ] && echo " — configure o proxy da prefeitura: ${DFP_DOMINIO_APP} → :8080 e ${DFP_DOMINIO_API} → :8000 (só /auth/v1, /rest/v1, /storage/v1, /functions/v1)")
  Painel (Studio)  só pela rede interna/túnel SSH: http://localhost:8000  (usuário dfp-admin; senha em deploy/supabase/.env → DASHBOARD_PASSWORD)
  Segredos ....... deploy/supabase/.env  (faça cópia segura; sem ele não há como recuperar o acesso)

FIM
if [ "${admins:-0}" = "0" ]; then
  echo "  PRÓXIMO PASSO: cadastre o 1º administrador:"
  echo "    bash deploy/primeiro-admin.sh \"NOME COMPLETO\" email@${DFP_DOMINIO_EMAIL:-prefeitura.gov.br} MATRÍCULA"
  echo "  e, no app, use \"Primeiro acesso\" com esse e-mail."
fi
echo "  Backup diário: bash deploy/backup.sh  (agende no cron — veja docs/INSTALACAO-SERVIDOR-PROPRIO.md §6)"
# o agendamento básico falhou (acima): o aviso é a ÚLTIMA coisa impressa
if [ -n "$AVISO_BASICO" ]; then printf '\n  %s\n' "$AVISO_BASICO"; fi
