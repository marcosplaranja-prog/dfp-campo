#!/usr/bin/env bash
# Backup do DFP Campo: banco (pg_dump formato custom) + arquivos (PDFs e fotos do Storage) + segredos.
#   bash deploy/backup.sh                 → deploy/backups/AAAAMMDD-HHMM/
#   DFP_BACKUP_DIR=/mnt/backup DFP_BACKUP_DIAS=30 bash deploy/backup.sh
# Agende (cron, todo dia às 2h):  0 2 * * * cd /opt/dfp && bash deploy/backup.sh >> /var/log/dfp-backup.log 2>&1
# Leve uma cópia para FORA do servidor (outro prédio/nuvem institucional). Teste a restauração (docs §6).
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
DEST="${DFP_BACKUP_DIR:-$AQUI/backups}/$(date +%Y%m%d-%H%M)"
DIAS="${DFP_BACKUP_DIAS:-30}"
mkdir -p "$DEST"; chmod 700 "$DEST"
cd "$AQUI/supabase"
docker compose exec -T db pg_dump -U postgres -d postgres -Fc --no-owner > "$DEST/banco.dump"
tar -czf "$DEST/storage.tar.gz" -C volumes storage
cp .env "$DEST/supabase.env"; cp "$AQUI/.env" "$DEST/dfp.env"; chmod 600 "$DEST"/*.env
( cd "$DEST" && sha256sum banco.dump storage.tar.gz > SHA256SUMS )
find "$(dirname "$DEST")" -mindepth 1 -maxdepth 1 -type d -mtime +"$DIAS" -exec rm -rf {} +
echo "ok: backup em $DEST ($(du -sh "$DEST" | cut -f1))"
