# photo-database

The PostgreSQL runtime for the photo album, plus the compose file that runs the whole stack. The three projects sit
side by side:

```
photo-album/
├── photo-database/   (this repo) PostgreSQL 18, role/extension init, backups, S3 setup, full-stack compose
├── photo-service/    Spring Boot API: owns the schema (Flyway migrations), media processing, access control
└── photo-ui/         Angular front end
```

**The schema is not defined here.** Flyway in photo-service creates and migrates it on startup. This repo only
creates the empty `photos` database, its non-superuser owner role, and the `citext`/`pg_trgm` extensions
(`db/init/01-app-role.sh`, run once when the volume is first created).

| File | Use |
|---|---|
| `compose.dev.yaml` | PostgreSQL (5432) and MinIO standing in for S3 (9000 API, 9001 console). For running photo-service from the IDE (`postgres` profile) without an AWS bucket. |
| `compose.yaml` | Full stack (ui, api, db) behind the shared edge Caddy. Publishes no ports. For the server. |
| `.env.example` | Every setting for both files. Copy it to `.env`. |
| `db/init/` | First-start init: app role, database, extensions. |
| `scripts/backup.sh`, `restore.sh` | Server backups (pg_dump, rotation, copy to S3) and restore drills. |
| `scripts/backup-cron.sh` | Nightly cron entry: runs `backup.sh`, logs, and sends a push notification if it fails. |
| `scripts/backup_db.ps1`, `restore_db.ps1` | The same for the dev database on Windows (used by the VS Code tasks). |
| `aws/` | S3 bucket, CORS, lifecycle and IAM setup for media storage. |
| `chart/` | Helm chart for running Postgres alone on Kubernetes (not used by the compose setup). |

Both compose files use the project name `photos`, so they share one data volume: `photos_photo_data`.

## Development database and object store (Windows, podman)

```powershell
podman machine start                      # if it isn't running
Copy-Item .env.example .env               # then set POSTGRES_SUPERUSER_PASSWORD, APP_DB_PASSWORD, MINIO_ROOT_PASSWORD
podman compose -f compose.dev.yaml up -d
podman compose -f compose.dev.yaml ps     # "healthy" after a few seconds
```

podman prints an "Executing external compose provider" banner on every `podman compose` call; set the user
environment variable `PODMAN_COMPOSE_WARNING_LOGS=false` to silence it.

Point photo-service at it with the `postgres` profile:
`SPRING_DATASOURCE_URL=jdbc:postgresql://localhost:5432/photos`, `SPRING_DATASOURCE_USERNAME=photos`,
`SPRING_DATASOURCE_PASSWORD=<APP_DB_PASSWORD>`, plus `MINIO_ROOT_USER` / `MINIO_ROOT_PASSWORD` for media. The
service creates the `photos` bucket on startup; browse it in the MinIO console at http://localhost:9001.

MinIO no longer publishes images on Docker Hub or Quay, so the dev stack uses Chainguard's build
(`cgr.dev/chainguard/minio:latest`, the only free tag). Production uses AWS S3 (see `aws/`); MinIO's default CORS
allows any origin and exposes `ETag`, which browser uploads need.

photo-service does **not** need this repo for its tests or its `local` profile. It starts its own throwaway
Postgres and MinIO with Testcontainers.

The init script runs only on an **empty** volume. To change the role or database name later, either run the SQL by
hand or start over with `podman compose -f compose.dev.yaml down -v`, which deletes all data.

### VS Code tasks

Ctrl+Shift+P → "Tasks: Run Task":

| Task | Shortcut (`.vscode/keybindings.json`) |
|---|---|
| Start / Stop / Restart Postgres | Ctrl+Alt+S / Ctrl+Alt+K / Ctrl+Alt+R |
| View Logs | Ctrl+Alt+L |
| Backup Database → `backups/photos-<timestamp>.dump` | Ctrl+Alt+B |
| Restore Latest Backup (DANGER: replaces the dev DB, after a safety backup) | Ctrl+Alt+Shift+R |
| psql Shell (app role / superuser), Show DB Sizes, List Volumes | |
| Validate Compose Files | |
| Clean All (DANGER: deletes the volume) | |
| Helm: Lint / Template / Install / Upgrade / Uninstall / Status | |

### LAN access

The dev database is published on `0.0.0.0:5432` so other machines on your LAN can reach it. Set `DB_BIND=127.0.0.1`
in `.env` to limit it to this machine. Allowing it through the Windows firewall (run as Administrator):

```powershell
New-NetFirewallRule -DisplayName "Allow Postgres 5432" -Direction Inbound -LocalPort 5432 -Protocol TCP -Action Allow
```

Never expose 5432 to the internet. Use an SSH tunnel instead (`ssh -L 5432:localhost:5432 user@host`).

## Server (full stack)

Prerequisites:
- The [edge](https://github.com/danielkr85/edge) project is running. It creates the `edge` network and terminates
  TLS. Its `sites/photos.caddy` routes `/api/*` to `photo-api:8080` and everything else to `photo-ui:80`, and its
  CSP allows the S3 bucket.
- The S3 bucket and IAM user exist (`aws/README.md`).
- photo-service and photo-ui are cloned next to this repo.

```bash
cp .env.example .env && chmod 600 .env
nano .env                      # DOMAIN, secrets, AWS settings, IMPORT_PATH
podman compose up -d --build
podman compose ps              # all services healthy
podman compose logs -f api
```

`IMPORT_PATH` is mounted **read-only** at `/import` in the API container. Admin server-side scans can read drives
mounted there, but can never change or delete their files.

### Backups

```bash
scripts/backup.sh                                # back up now, here and to S3 (--local: here only)
scripts/restore.sh backups/daily/<file>.dump     # drill: restores into a scratch DB and compares row counts
scripts/restore.sh <file> --production           # replace the live DB (asks for confirmation, backs up first)
```

These scripts back up only the database: metadata, tags, users and grants. The media is in S3, protected by
versioning (see `aws/README.md`). Set `COMPOSE="docker compose"` to run the scripts with Docker instead of podman.

Nightly from cron (the server's clock is UTC). The log is `backups/backup.log`; a failure sends a push notification
through the edge project's ntfy topic:

```
0 8 * * * COMPOSE="docker compose" $HOME/photo-album/photo-database/scripts/backup-cron.sh
```

| Where | Copies |
|---|---|
| `backups/` on the server | 14 daily, 8 weekly |
| `s3://<APP_S3_BUCKET>/database-backups/daily/photos-<day of month>.dump` | the last month, one per day; each is replaced a month later |
| `s3://<APP_S3_BUCKET>/database-backups/monthly/photos-<yyyy-mm>.dump` | one per month, kept for good |

#### After losing the server

1. Set up the new server as above, with the **same** `APP_S3_BUCKET` (the media is still there). The secrets in `.env`
   are not in the backup: create new ones, and a new access key for the `photo-service` IAM user if the old one is lost.
2. Download the newest dump from the S3 console, or `aws s3 cp s3://BUCKET/database-backups/daily/photos-DD.dump .`
   (sort by date: the numbers are days of the month).
3. `docker compose up -d db`, then `COMPOSE="docker compose" scripts/restore.sh photos-DD.dump --production`.
4. `docker compose up -d --build`. Leave the nightly cron job off until the library looks right.

## Security notes
- The application connects as `photos`, which is not a superuser and owns only its own database. The `postgres`
  superuser is for administration only.
- In `compose.yaml` the database sits on an internal network with no published port and no internet route.
