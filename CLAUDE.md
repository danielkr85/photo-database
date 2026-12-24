# Project Rules — photo-database

PostgreSQL runtime for the photo album, plus the full-stack compose file. Sibling projects: `../photo-service`
(Spring Boot API, **owns the schema via Flyway**) and `../photo-ui` (Angular). Brand-new project with no data worth
migrating: change things directly, no compatibility shims.

## What lives here (and what doesn't)
- `compose.dev.yaml`: DB + MinIO (Chainguard image; S3 stand-in), publishes 5432, 9000, 9001 (dev). `compose.yaml`: ui + api + db behind the shared edge Caddy,
  no published ports (server). Both use project name `photos` → volume `photos_photo_data`, container `photos_db`
  (dev). Keep db settings in the two files identical.
- `db/init/01-app-role.sh` runs only on an empty volume: creates the non-superuser `photos` role + database and the
  `citext`/`pg_trgm` extensions. **Never put tables here**: schema changes are Flyway migrations in photo-service.
- Backups are pg_dump (custom format), never volume exports. Restores pre-create the extensions as superuser and
  filter `EXTENSION` entries out of the pg_restore list (the app role can't restore them).
- `scripts/backup.sh` copies each dump to `database-backups/` in the media bucket with curl (SigV4, no AWS CLI on the
  server). It never deletes there, and a restore's safety backup stays local: keep both, so a rebuilt, empty server
  can't destroy the good copies.
- `aws/`: S3 bucket/CORS/lifecycle/IAM docs. `chart/`: legacy standalone Helm chart, not used by compose.

## Conventions
- Postgres image is pinned to a major (`postgres:18-alpine`); a major upgrade needs dump/restore.
- Every setting is an env var documented in `.env.example`; required ones use `${VAR:?message}`.
- Shell scripts take `COMPOSE` (default `podman compose`) and must stay LF (`.gitattributes`); `.ps1` stays CRLF.
- In PowerShell 5.1, don't redirect native stderr (`2>&1`) under `$ErrorActionPreference = 'Stop'`: podman's
  banner on stderr becomes a terminating error.

## Verify after changes
- `podman compose -f compose.dev.yaml config --quiet` and (with placeholder env vars) the same for `compose.yaml`.
- Fresh volume: `podman compose -f compose.dev.yaml down -v && podman compose -f compose.dev.yaml up -d`, then check
  the role is not a superuser and the extensions exist.
- Backup/restore round-trip of a scratch table (`scripts/backup_db.ps1`, `scripts/restore_db.ps1 -Dump <file>`;
  on bash: `COMPOSE_FILE=compose.dev.yaml scripts/backup.sh --local` then `scripts/restore.sh <file>`). Drop the table and
  delete `backups/` afterwards.
