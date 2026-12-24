#!/usr/bin/env bash
# Nightly entry point for cron: runs backup.sh and sends a push notification when it fails, through the edge
# project's ntfy settings (edge/scripts/lib.sh). Override the edge folder with EDGE_DIR. Logs to backups/backup.log.
set -uo pipefail

cd "$(dirname "$0")/.."
EDGE_DIR=${EDGE_DIR:-$HOME/edge}
mkdir -p backups && chmod 700 backups
exec >> backups/backup.log 2>&1

echo "== $(date -Is)"
scripts/backup.sh && exit 0

echo "Backup FAILED" >&2
cd "$EDGE_DIR" && . scripts/lib.sh \
    && notify "Photo album backup failed" high warning "Last night's database backup did not finish. See photo-database/backups/backup.log on the server." \
    || echo "The failure notification could not be sent" >&2
exit 1
