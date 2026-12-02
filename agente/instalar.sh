#!/usr/bin/env bash
# =============================================================================
# instalar.sh — instala ou atualiza o agente de integração do DFP Campo (dfp-agente) num servidor Linux da prefeitura.
#
#   sudo bash instalar.sh [--binario ./dfp-agente] [--iniciar]        instala (ou atualiza) e habilita o serviço
#   sudo bash instalar.sh --segredo <nome>                             grava um segredo lido da entrada padrão (sem eco)
#   sudo bash instalar.sh --atualizar --binario ./dfp-agente-novo      troca o binário e reinicia
#
# O que faz (idempotente — rodar de novo não estraga nada):
#   - usuário de sistema dfp-agente (sem shell, sem senha, sem privilégio);
#   - /etc/dfp-agente/config.toml (do config.exemplo.toml, se ainda não existir) — 0640 root:dfp-agente, SEM segredos;
#   - /etc/dfp-agente/segredos/ (0700 root) — um arquivo 0600 por segredo; a chave do diário é gerada aqui;
#   - /var/lib/dfp-agente (0700 dfp-agente) — diário local cifrado;
#   - /usr/local/bin/dfp-agente (binário do deno compile) e /opt/dfp-agente (README e pacote SQL para o DBA);
#   - unidade systemd endurecida + drop-in com LoadCredential= para cada segredo (o processo recebe os segredos em
#     $CREDENTIALS_DIRECTORY; nenhum segredo em variável de ambiente, linha de comando ou arquivo legível pelo serviço).
# Segredos: dfp_segredo_ecidade, dfp_segredo_sei (HMAC dos conectores — o DFP mostra UMA vez na rotação),
#           ecidade_senha (papel dfp_agente), sei_chave_acesso (IdentificacaoServico do SEI), diario_chave (gerada).
# Para testes de empacotamento: --raiz <dir> (instala sob um prefixo), --sem-usuario, --sem-systemd.
# =============================================================================
set -euo pipefail
umask 077

AQUI="$(cd "$(dirname "$0")" && pwd)"
RAIZ=""
BINARIO=""
SEM_USUARIO=0
SEM_SYSTEMD=0
INICIAR=0
ATUALIZAR=0
SEGREDO=""
USUARIO="dfp-agente"
NOMES_SEGREDOS="dfp_segredo_ecidade dfp_segredo_sei ecidade_senha sei_chave_acesso diario_chave"

while [ $# -gt 0 ]; do
  case "$1" in
    --raiz) RAIZ="${2:?}"; shift 2 ;;
    --binario) BINARIO="${2:?}"; shift 2 ;;
    --sem-usuario) SEM_USUARIO=1; shift ;;
    --sem-systemd) SEM_SYSTEMD=1; shift ;;
    --iniciar) INICIAR=1; shift ;;
    --atualizar) ATUALIZAR=1; shift ;;
    --segredo) SEGREDO="${2:?}"; shift 2 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "opção desconhecida: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$RAIZ" ] && [ "$(id -u)" != "0" ]; then
  echo "ERRO: rode como root (sudo bash instalar.sh)" >&2
  exit 1
fi

ETC="$RAIZ/etc/dfp-agente"
SEG="$ETC/segredos"
VAR="$RAIZ/var/lib/dfp-agente"
OPT="$RAIZ/opt/dfp-agente"
BIN="$RAIZ/usr/local/bin/dfp-agente"
UNIDADE="$RAIZ/etc/systemd/system/dfp-agente.service"
DROPIN="$RAIZ/etc/systemd/system/dfp-agente.service.d"

dono() { # dono <usuario:grupo> <caminho…>
  local d="$1"; shift
  if [ "$SEM_USUARIO" = 0 ]; then chown "$d" "$@"; fi
}

valido_nome() {
  case " $NOMES_SEGREDOS " in *" $1 "*) return 0 ;; esac
  echo "ERRO: segredo desconhecido: $1 (use: $NOMES_SEGREDOS)" >&2
  return 1
}

gerar_dropin() {
  [ "$SEM_SYSTEMD" = 1 ] && [ -z "$RAIZ" ] && return 0
  mkdir -p "$DROPIN"
  chmod 755 "$DROPIN"
  {
    echo "# gerado por instalar.sh — um LoadCredential por segredo existente (não edite à mão; rode instalar.sh de novo)"
    echo "[Service]"
    for n in $NOMES_SEGREDOS; do
      [ -s "$SEG/$n" ] && echo "LoadCredential=$n:/etc/dfp-agente/segredos/$n"
    done
  } > "$DROPIN/credenciais.conf.tmp"
  chmod 644 "$DROPIN/credenciais.conf.tmp"
  mv "$DROPIN/credenciais.conf.tmp" "$DROPIN/credenciais.conf"
}

recarregar_systemd() {
  [ "$SEM_SYSTEMD" = 1 ] && return 0
  systemctl daemon-reload
}

# ------------------------------------------------------------------ --segredo <nome>: lê da entrada padrão
if [ -n "$SEGREDO" ]; then
  valido_nome "$SEGREDO"
  mkdir -p "$SEG"; chmod 700 "$SEG"
  if [ -t 0 ]; then
    printf 'Valor de %s (não aparece na tela): ' "$SEGREDO" >&2
    IFS= read -r -s valor; echo >&2
  else
    IFS= read -r valor || true
  fi
  if [ -z "${valor:-}" ]; then echo "ERRO: valor vazio" >&2; exit 1; fi
  tmp="$(mktemp "$SEG/.novo.XXXXXX")"
  printf '%s' "$valor" > "$tmp"
  unset valor
  chmod 600 "$tmp"
  mv "$tmp" "$SEG/$SEGREDO"
  gerar_dropin
  recarregar_systemd
  echo "segredo $SEGREDO gravado em $SEG/$SEGREDO (0600). Para valer: systemctl restart dfp-agente (ou systemctl reload dfp-agente)."
  exit 0
fi

# ------------------------------------------------------------------ binário
if [ -z "$BINARIO" ]; then
  for c in "$AQUI/dfp-agente" "$AQUI/dist/dfp-agente"; do [ -x "$c" ] && BINARIO="$c" && break; done
fi
if [ -z "$BINARIO" ] || [ ! -f "$BINARIO" ]; then
  echo "ERRO: binário não encontrado. Gere com 'deno task compilar' (em agente/) ou informe --binario <arquivo>" >&2
  exit 1
fi

# ------------------------------------------------------------------ usuário
if [ "$SEM_USUARIO" = 0 ] && ! id "$USUARIO" >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/dfp-agente --no-create-home --shell /usr/sbin/nologin \
          --comment "DFP Campo - agente de integracao" "$USUARIO"
fi

# ------------------------------------------------------------------ diretórios
mkdir -p "$ETC" "$SEG" "$VAR" "$OPT/sql" "$(dirname "$BIN")"
chmod 750 "$ETC"; dono "root:$USUARIO" "$ETC"
chmod 700 "$SEG"; dono "root:root" "$SEG"
chmod 700 "$VAR"; dono "$USUARIO:$USUARIO" "$VAR"
chmod 755 "$OPT" "$OPT/sql"

# ------------------------------------------------------------------ binário e documentação
install -m 755 "$BINARIO" "$BIN.novo"
mv -f "$BIN.novo" "$BIN"
for f in README.md config.exemplo.toml; do [ -f "$AQUI/$f" ] && install -m 644 "$AQUI/$f" "$OPT/$f"; done
for f in dfp_integracao_ecidade.sql papeis.sql desinstalar.sql; do [ -f "$AQUI/sql/$f" ] && install -m 644 "$AQUI/sql/$f" "$OPT/sql/$f"; done

# ------------------------------------------------------------------ configuração (nunca sobrescreve a existente)
if [ ! -f "$ETC/config.toml" ]; then
  install -m 640 "$AQUI/config.exemplo.toml" "$ETC/config.toml"
  dono "root:$USUARIO" "$ETC/config.toml"
  echo "criado $ETC/config.toml a partir do exemplo — edite os valores do município"
fi
if grep -Eiq '^[[:space:]]*[A-Za-z_]*(segredo|senha|password|token|chave_acesso)[A-Za-z_]*[[:space:]]*=' "$ETC/config.toml"; then
  echo "ATENÇÃO: $ETC/config.toml parece ter um segredo; o agente vai recusar. Mova-o com: instalar.sh --segredo <nome>" >&2
fi

# ------------------------------------------------------------------ segredos
if [ ! -s "$SEG/diario_chave" ]; then
  head -c 32 /dev/urandom | base64 > "$SEG/.diario_chave.tmp"
  chmod 600 "$SEG/.diario_chave.tmp"
  mv "$SEG/.diario_chave.tmp" "$SEG/diario_chave"
  echo "gerada a chave do diário ($SEG/diario_chave). Guarde uma cópia no cofre: sem ela o diário não abre."
fi
for f in "$SEG"/*; do
  [ -f "$f" ] || continue
  chmod 600 "$f"
  dono "root:root" "$f"
done
gerar_dropin

# ------------------------------------------------------------------ systemd
if [ "$SEM_SYSTEMD" = 0 ]; then
  install -m 644 "$AQUI/dfp-agente.service" "$UNIDADE"
  systemctl daemon-reload
  systemctl enable dfp-agente.service >/dev/null
  if [ "$ATUALIZAR" = 1 ] && systemctl is-active --quiet dfp-agente.service; then
    systemctl restart dfp-agente.service
    echo "agente atualizado e reiniciado"
  elif [ "$INICIAR" = 1 ]; then
    systemctl restart dfp-agente.service
  fi
elif [ -n "$RAIZ" ]; then
  mkdir -p "$(dirname "$UNIDADE")"
  install -m 644 "$AQUI/dfp-agente.service" "$UNIDADE"
fi

faltam=""
for n in dfp_segredo_ecidade ecidade_senha; do [ -s "$SEG/$n" ] || faltam="$faltam $n"; done
cat <<FIM
dfp-agente instalado ($("$BIN" versao 2>/dev/null | tr -d '\n ' || echo "versão indisponível")).
Próximos passos:
  1. edite $ETC/config.toml (URL do DFP, conector, banco do e-Cidade; SEI se for o caso)
  2. grave os segredos (o valor é lido da entrada padrão, nunca da linha de comando):
       sudo bash $AQUI/instalar.sh --segredo dfp_segredo_ecidade
       sudo bash $AQUI/instalar.sh --segredo ecidade_senha${faltam:+
     (ainda faltam:$faltam)}
  3. confira tudo:  sudo $BIN verificar --config $ETC/config.toml
  4. inicie:        sudo systemctl start dfp-agente && journalctl -u dfp-agente -f
FIM
