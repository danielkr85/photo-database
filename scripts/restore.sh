#!/usr/bin/env bash
# Restore a pg_dump file produced by backup.sh.
#
#   scripts/restore.sh <dump>                 restore drill: loads into a scratch database (photos_restore_test)
#                                             and compares row counts with the live database. Touches nothing live.
#   scripts/restore.sh <dump> --production    replaces the live database (stops the API while restoring).
set -euo pipefail

cd "$(dirname "$0")/.."
COMPOSE=${COMPOSE:-podman compose}

dump=${1:?usage: scripts/restore.sh <dump-file> [--production]}
mode=${2:-}
[ -f "$dump" ] || { echo "No such file: $dump" >&2; exit 1; }

db_sh() { $COMPOSE exec -T db sh -c "$1"; }

# Recreates the given database owned by the app role and loads the dump into it. The extensions are created by
# the superuser first, as db/init does on a fresh volume.
load_into() {
    local target=$1
    db_sh "dropdb -U \"\$POSTGRES_USER\" --if-exists --force $target \
        && createdb -U \"\$POSTGRES_USER\" -O \"\$APP_DB_USER\" $target \
        && psql -U \"\$POSTGRES_USER\" -d $target -qc 'CREATE EXTENSION IF NOT EXISTS citext; CREATE EXTENSION IF NOT EXISTS pg_trgm;'"
    # Extensions (and their comments) were created above by the superuser; the app role may not restore them.
    $COMPOSE exec -T db sh -c "cat > /tmp/restore.dump" < "$dump"
    db_sh "pg_restore --list /tmp/restore.dump | grep -v ' EXTENSION ' > /tmp/restore.list \
        && pg_restore -U \"\$POSTGRES_USER\" --no-owner --role=\"\$APP_DB_USER\" --exit-on-error \
            -L /tmp/restore.list -d $target /tmp/restore.dump; rc=\$?; rm -f /tmp/restore.dump /tmp/restore.list; exit \$rc"
}

# Row counts of every table in the public schema (works whatever migrations have added).
row_counts() {
    db_sh "psql -U \"\$POSTGRES_USER\" -d $1 -At -c \"
        select coalesce(string_agg(t || '=' || (xpath('/row/c/text()',
            query_to_xml('select count(*) as c from public.' || quote_ident(t), false, true, '')))[1]::text,
            ' ' order by t), '(no tables)')
        from (select tablename as t from pg_tables where schemaname = 'public') s\""
}

if [ "$mode" = "--production" ]; then
    read -r -p "This REPLACES the live database with $dump. Type RESTORE to continue: " answer
    [ "$answer" = "RESTORE" ] || { echo "Aborted."; exit 1; }
    echo "Taking a safety backup of the current database first..."
    scripts/backup.sh --local # not to S3: on a rebuilt server this dump is empty
    $COMPOSE stop api || true
    live=$(db_sh 'printf %s "$APP_DB_NAME"')
    load_into "$live"
    $COMPOSE start api || true
    echo "Restored $dump into $live. Rows: $(row_counts "$live")"
else
    load_into photos_restore_test
    live=$(db_sh 'printf %s "$APP_DB_NAME"')
    echo "Restore drill OK."
    echo "  restored: $(row_counts photos_restore_test)"
    echo "  live:     $(row_counts "$live")"
    db_sh 'dropdb -U "$POSTGRES_USER" --force photos_restore_test'
fi
