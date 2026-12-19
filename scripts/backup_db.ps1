# scripts/backup_db.ps1
# Development backup of the dev database (compose.dev.yaml) as a pg_dump custom-format file in .\backups.
# The server uses scripts/backup.sh instead.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

New-Item -ItemType Directory -Force -Path .\backups | Out-Null
$file = ".\backups\photos-$(Get-Date -Format 'yyyy-MM-dd_HHmmss').dump"

# Stream through the container's own file system: PowerShell 5 pipes would corrupt binary output.
podman compose -f compose.dev.yaml exec -T db sh -c 'pg_dump -U "$APP_DB_USER" -d "$APP_DB_NAME" --format=custom --compress=9 -f /tmp/backup.dump && pg_restore --list /tmp/backup.dump > /dev/null'
if ($LASTEXITCODE -ne 0) { throw 'pg_dump failed' }
podman cp photos_db:/tmp/backup.dump $file
if ($LASTEXITCODE -ne 0) { throw 'copying the dump out of the container failed' }
podman compose -f compose.dev.yaml exec -T db rm -f /tmp/backup.dump

Write-Host "Backup written: $file ($([math]::Round((Get-Item $file).Length / 1KB)) KiB)"
