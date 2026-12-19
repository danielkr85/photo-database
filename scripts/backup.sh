#!/usr/bin/env bash
# Consistent logical backup of the photos database (pg_dump custom format). Media itself lives in S3 and is not
# part of this backup (enable S3 versioning / replication for that, see aws/README.md).
# Keeps 14 daily and 8 weekly (Sunday) dumps under backups/, then copies them off-site with rclone when
# BACKUP_RCLONE_REMOTE is set in .env. Schedule it nightly (cron or a systemd timer).
#
#   scripts/backup.sh                      uses compose.yaml (server)
#   COMPOSE_FILE=compose.dev.yaml scripts/backup.sh
set -euo pipefail

cd "$(dirname "$0")/.."
COMPOSE=${COMPOSE:-podman compose}
DAILY_KEEP_DAYS=14
WEEKLY_KEEP_DAYS=56

remote=$(grep -E '^BACKUP_RCLONE_REMOTE=' .env 2>/dev/null | cut -d= -f2- || true)

mkdir -p backups/daily backups/weekly
chmod 700 backups

stamp=$(date +%F_%H%M%S) # seconds: a pre-restore safety backup must never overwrite the dump being restored
file="backups/daily/photos-${stamp}.dump"
tmp="${file}.partial"

# Runs inside the db container as the application role (it owns every object, so the dump is complete).
$COMPOSE exec -T db sh -c 'pg_dump -U "$APP_DB_USER" -d "$APP_DB_NAME" --format=custom --compress=9' > "$tmp"

# A dump that pg_restore cannot list is useless: fail loudly instead of rotating good backups away.
$COMPOSE exec -T db pg_restore --list < "$tmp" > /dev/null
mv "$tmp" "$file"
chmod 600 "$file"
echo "Backup written: $file ($(du -h "$file" | cut -f1))"

if [ "$(date +%u)" = "7" ]; then
    cp "$file" backups/weekly/
fi

find backups/daily -name 'photos-*.dump' -mtime +"$DAILY_KEEP_DAYS" -delete
find backups/weekly -name 'photos-*.dump' -mtime +"$WEEKLY_KEEP_DAYS" -delete

if [ -n "$remote" ]; then
    rclone sync backups "$remote" --exclude '*.partial'
    echo "Off-site copy synced to $remote"
else
    echo "WARNING: BACKUP_RCLONE_REMOTE is not set; backups exist only on this machine." >&2
fi
