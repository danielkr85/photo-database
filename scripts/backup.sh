#!/usr/bin/env bash
# Consistent logical backup of the photos database (pg_dump custom format), kept on this machine and in S3.
# Media itself already lives in S3 and is not part of this backup (see aws/README.md).
#
#   scripts/backup.sh                      uses compose.yaml (server); schedule it nightly from cron
#   scripts/backup.sh --local              no S3 copy (restore.sh uses it for its safety backup)
#   COMPOSE_FILE=compose.dev.yaml scripts/backup.sh --local
#
# On this machine: 14 daily and 8 weekly (Sunday) dumps under backups/.
# In the media bucket, under database-backups/: daily/photos-<day of month>.dump, replaced a month later, and
# monthly/photos-<yyyy-mm>.dump, kept for good. Nothing is ever deleted there, so neither a run of failed
# backups nor a run on a new, empty server can clear out the good copies.
set -euo pipefail

cd "$(dirname "$0")/.."
COMPOSE=${COMPOSE:-podman compose}
DAILY_KEEP_DAYS=14
WEEKLY_KEEP_DAYS=56

setting() { grep -E "^$1=" .env | tail -n 1 | cut -d= -f2- | tr -d '\r' || true; }

# upload <file> <key>: S3 rejects the file unless it arrives with the checksum computed here.
upload() {
    local checksum
    checksum=$(openssl dgst -sha256 -binary "$1" | base64)
    # The keys go through stdin, because command-line arguments are visible to every user of the machine.
    printf 'user = "%s:%s"\n' "$access_key" "$secret_key" | curl -K - -fsS --retry 5 --retry-all-errors \
        --connect-timeout 20 --max-time 900 -o /dev/null \
        --aws-sigv4 "aws:amz:$region:s3" -H "x-amz-checksum-sha256: $checksum" \
        -T "$1" "https://$bucket.s3.$region.amazonaws.com/$2"
    echo "Copied to s3://$bucket/$2"
}

case "${1:-}" in
    "") cloud=true ;;
    --local) cloud=false ;;
    *) echo "usage: scripts/backup.sh [--local]" >&2; exit 2 ;;
esac

mkdir -p backups/daily backups/weekly
chmod 700 backups

stamp=$(date +%F_%H%M%S) # seconds: a pre-restore safety backup must never overwrite the dump being restored
file="backups/daily/photos-${stamp}.dump"
tmp="${file}.partial"
trap 'rm -f "$tmp"' EXIT

# Runs inside the db container as the application role (it owns every object, so the dump is complete).
$COMPOSE exec -T db sh -c 'pg_dump -U "$APP_DB_USER" -d "$APP_DB_NAME" --format=custom --compress=9' < /dev/null > "$tmp"

# A dump that pg_restore cannot list is useless: fail loudly instead of rotating good backups away.
$COMPOSE exec -T db pg_restore --list < "$tmp" > /dev/null
chmod 600 "$tmp"
mv "$tmp" "$file"
echo "Backup written: $file ($(du -h "$file" | cut -f1))"

if [ "$(date +%u)" = "7" ]; then
    cp -p "$file" backups/weekly/
fi

find backups/daily -name 'photos-*.dump' -mtime +"$DAILY_KEEP_DAYS" -delete
find backups/weekly -name 'photos-*.dump' -mtime +"$WEEKLY_KEEP_DAYS" -delete

if $cloud; then
    region=$(setting AWS_REGION)
    bucket=$(setting APP_S3_BUCKET)
    access_key=$(setting AWS_ACCESS_KEY_ID)
    secret_key=$(setting AWS_SECRET_ACCESS_KEY)
    if [ -z "$region" ] || [ -z "$bucket" ] || [ -z "$access_key" ] || [ -z "$secret_key" ]; then
        echo "No S3 copy made: AWS_REGION, APP_S3_BUCKET and the AWS keys must be set in .env." >&2
        exit 1
    fi
    upload "$file" "database-backups/daily/photos-${stamp:8:2}.dump"
    upload "$file" "database-backups/monthly/photos-${stamp:0:7}.dump"
fi
