# scripts/restore_db.ps1
# Replaces the dev database (compose.dev.yaml) with the newest .\backups\photos-*.dump (or the file given).
# DANGER: everything in the dev database is replaced. Takes a safety backup first.
param([string]$Dump)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

if (-not $Dump) {
    $latest = Get-ChildItem -Path .\backups\photos-*.dump -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latest) { Write-Host 'No backup found in .\backups'; exit 1 }
    $Dump = $latest.FullName
}
Write-Host "Restoring backup: $Dump"

& "$PSScriptRoot\backup_db.ps1"

podman cp $Dump photos_db:/tmp/restore.dump
if ($LASTEXITCODE -ne 0) { throw 'copying the dump into the container failed' }

# Recreate the app database owned by the app role, add the extensions (superuser only), then load the dump.
$restore = @'
set -e
dropdb -U "$POSTGRES_USER" --if-exists --force "$APP_DB_NAME"
createdb -U "$POSTGRES_USER" -O "$APP_DB_USER" "$APP_DB_NAME"
psql -U "$POSTGRES_USER" -d "$APP_DB_NAME" -qc 'CREATE EXTENSION IF NOT EXISTS citext; CREATE EXTENSION IF NOT EXISTS pg_trgm;'
# Extensions (and their comments) were created above by the superuser; the app role may not restore them.
pg_restore --list /tmp/restore.dump | grep -v ' EXTENSION ' > /tmp/restore.list
pg_restore -U "$POSTGRES_USER" --no-owner --role="$APP_DB_USER" --exit-on-error -L /tmp/restore.list -d "$APP_DB_NAME" /tmp/restore.dump
rm -f /tmp/restore.dump /tmp/restore.list
'@
podman compose -f compose.dev.yaml exec -T db sh -c $restore
if ($LASTEXITCODE -ne 0) { throw 'restore failed (the safety backup is in .\backups)' }
Write-Host 'Restore complete.'
