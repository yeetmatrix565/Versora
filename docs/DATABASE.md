# Local database runbook

Versora uses one local PostgreSQL 18 cluster with pgvector 0.8.7, run by Docker Compose and shared by every Git worktree, plus a pgAdmin 4 sidecar for local administration. Isolation is per database, not per container.

| Worktree | Role | Dev database | Test database |
| --- | --- | --- | --- |
| main | `versora_main` | `versora_main` | `versora_main_test` |
| Codex | `versora_codex` | `versora_codex` | `versora_codex_test` |
| OpenCode | `versora_opencode` | `versora_opencode` | `versora_opencode_test` |
| Mistral | `versora_mistral` | `versora_mistral` | `versora_mistral_test` |

The cluster superuser is `versora_bootstrap`. It is used only for administrative operations: provisioning, inspection, backup and restore. Application roles have no `SUPERUSER`, `CREATEDB`, `CREATEROLE`, `REPLICATION` or `BYPASSRLS` attribute, and `CONNECT` is revoked from `PUBLIC` on every application database.

## Prerequisites

- Docker Desktop installed and running with Linux containers.
- PowerShell 5.1 or newer.
- No host process on port `5433` (PostgreSQL) or `5050` (pgAdmin). The native PostgreSQL service on this machine uses `5432` and is not used by Versora.

The scripts locate the Docker CLI in `PATH` or in the per-user Docker Desktop install and prepend its `resources\bin` directory so `docker-credential-desktop` and Compose resolve.

## First-time setup

```powershell
.\scripts\db\init-env.ps1
.\scripts\db\up.ps1
.\scripts\db\use.ps1 -Worktree opencode
```

- `init-env.ps1` writes `%USERPROFILE%\.versora\db.env` from `infra\db.env.example` with 43-character URL-safe passwords. The file is outside the repository. Set `VERSORA_DB_ENV` to use another path.
- `up.ps1` validates the environment, starts PostgreSQL and pgAdmin, waits for both health checks, provisions roles/databases/extensions and prints status.
- `use.ps1` writes this worktree's `DATABASE_URL` and `TEST_DATABASE_URL` into the gitignored `.env`, preserving other keys.
- `show-pgadmin.ps1` prints the pgAdmin URL, login email and password.

Use the matching `-Worktree` value in every checkout: `main`, `codex`, `opencode` or `mistral`.

To see a URL without writing `.env`:

```powershell
.\scripts\db\show-url.ps1 -Worktree opencode
```

That output contains a secret; do not commit it or paste it into chat.

## Daily commands

```powershell
.\scripts\db\up.ps1                 # start and provision; safe to re-run
.\scripts\db\status.ps1             # containers, volumes, ports, databases
.\scripts\db\verify.ps1             # full connectivity, isolation and restore test
.\scripts\db\down.ps1               # stop, keep the volumes
.\scripts\db\psql.ps1 -Worktree opencode
.\scripts\db\psql.ps1 -Worktree opencode -Test -Command "select current_user, current_database();"
.\scripts\db\show-pgadmin.ps1
```

`down.ps1 -Volumes -Force` deletes the shared database and pgAdmin volumes, including every worktree's data. It requires `-Force` on purpose. `docker system prune --volumes` has the same destructive effect; do not run it while Versora needs its data.

The stack is shared. Stopping it affects all worktrees. Start it from any checkout; the fixed Compose project name, volume names and machine-level env keep the cluster identical.

## pgAdmin

pgAdmin 4 9.19.0 runs at `http://127.0.0.1:5050/`. The default login is `admin@versora.dev`; `.\scripts\db\show-pgadmin.ps1` prints the generated password.

The container starts with one preloaded server, `Versora (Docker)`:

- Host `postgres` (the Compose service name), port `5432`.
- Username `versora_bootstrap`, maintenance database `postgres`.
- The database password is not imported from `servers.json` because pgAdmin does not import password fields. `up.ps1` generates a pgpass file from `POSTGRES_SUPERUSER_PASSWORD` in `%USERPROFILE%\.versora\pgadmin\`, and the container copies it into the pgAdmin user's storage directory.

`servers.json` and the pgpass file are regenerated on every `up`. `PGADMIN_REPLACE_SERVERS_ON_STARTUP=True` means servers added manually in the UI are replaced on the next start.

The `versora_pgadmin_data` volume persists pgAdmin's configuration database. `PGADMIN_DEFAULT_EMAIL` and `PGADMIN_DEFAULT_PASSWORD` are only used when that database is first created. If the login must change, remove only the pgAdmin volume; PostgreSQL data is untouched:

```powershell
docker compose --env-file "$env:USERPROFILE\.versora\db.env" -f infra\compose.yaml rm -sf pgadmin
docker volume rm versora_pgadmin_data
.\scripts\db\up.ps1
```

pgAdmin listens on loopback over plain HTTP and is a local development tool. It connects as the bootstrap superuser, so treat its login as a privileged credential. Do not expose port `5050` or deploy this service to production.

## Provisioning

`provision.ps1` is idempotent. It:

1. Creates or updates the four login roles with the passwords from the machine-level env file.
2. Creates the dev and test databases with `TEMPLATE template0` and `ENCODING 'UTF8'`.
3. Assigns ownership to the worktree role.
4. Revokes all database privileges from `PUBLIC` and grants `CONNECT`/`TEMPORARY` to the owner.
5. Revokes `PUBLIC` access to the `postgres` maintenance database.
6. Connects to every application database and creates the `vector` extension as the bootstrap superuser.

Passwords are sent to `psql` over stdin, never as command-line arguments. Re-running provisioning repairs role attributes and passwords without touching table data.

`init-env.ps1 -Force` rotates every password; re-run `provision.ps1` and refresh each worktree's `.env` afterwards.

## Test databases

Each worktree has a dedicated `_test` database owned by the same role, so tests run with the same privileges as the application and cannot reach another worktree's data.

```powershell
.\scripts\db\reset-test-db.ps1 -Worktree opencode
```

This drops and recreates `versora_opencode_test` with `WITH (FORCE)`, then reinstalls pgvector. Only names matching `versora_<worktree>_test` are accepted. Tests should read `TEST_DATABASE_URL` and never the dev URL.

Parallel test workers inside one worktree currently share that one test database. Per-worker databases are deferred until the test suite needs them.

## Migrations

Alembic is not part of this repository yet; it arrives with the backend foundation. The contract is fixed now:

- Run migrations from your worktree against your own `DATABASE_URL`.
- The application role is the database owner, so it can create tables, indexes and types without superuser rights.
- Extensions are provisioned by the bootstrap role. Migrations must not require superuser.
- Never point a migration at another worktree's database.
- When migration branches diverge after a merge, resolve them with a merge revision before applying.

Once Alembic exists, the command is `alembic upgrade head` with `DATABASE_URL` loaded from the worktree `.env`.

## Backup and restore

Backups use PostgreSQL's custom format and are written through the container's `/backups` mount into the machine-level `%USERPROFILE%\.versora\backups` directory. The path is fixed in `VERSORA_DB_BACKUP_DIR` so every worktree sees the same backups. This avoids PowerShell text redirection corrupting binary output and avoids tying backups to whichever checkout started the container.

```powershell
.\scripts\db\backup.ps1 -Worktree opencode -Test
.\scripts\db\restore.ps1 -Worktree opencode -Test -File 20260101-120000-versora_opencode_test.dump
```

Restore uses `pg_restore --clean --if-exists --exit-on-error`. It replaces objects in the target database. Restoring anything other than a `_test` database requires `-Force`.

Dumps contain table data, owners and ACLs, but not role definitions or passwords. Roles are recreated by `provision.ps1`. Backups are local files containing application data; protect and retain them deliberately. Encryption and retention automation are not implemented yet.

## Verification

`verify.ps1` fails if any of these checks fail:

- container health, PostgreSQL 18 line, UTF8, SCRAM host authentication and password hashing;
- pgAdmin container health, HTTP ping, preloaded server definition, pgpass connectivity, loopback port and data volume;
- pgvector 0.8.7 in all eight databases and a known L2 distance in one of them;
- least-privilege attributes for all four application roles;
- an isolation matrix: each role connects to its own dev and test database, is denied every peer dev and test database, and is denied the `postgres` maintenance database;
- denial of `CREATE ROLE` for an application role;
- loopback-only binding for both published ports and both named volumes;
- data survival across a container restart and a full `down`/`up` recreation;
- a dump/drop/restore round trip of a table with a `vector(3)` column;
- test database reset;
- `.env` remaining untracked, the backup and pgAdmin directories outside the repository, and the generated passwords absent from tracked files.

Use `-SkipPersistence` or `-SkipBackupRestore` to omit the disruptive phases.

## Troubleshooting

**`Docker engine is not running`** — start Docker Desktop and wait for the engine indicator.

**`docker: command not found`** — the scripts fall back to `%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe`. For interactive use, add that directory to your user `PATH`.

**Port 5433 already in use** — find the listener with `Get-NetTCPConnection -LocalPort 5433 -State Listen`, stop it, or change `VERSORA_DB_PORT` and update every worktree URL.

**Port 5050 already in use** — find the listener with `Get-NetTCPConnection -LocalPort 5050 -State Listen`, stop it, or change `VERSORA_PGADMIN_PORT`.

**pgAdmin rejects the login email** — pgAdmin refuses special-use domains such as `.local`. Use a normal domain shape such as `admin@versora.dev`.

**pgAdmin login stops working after changing the env** — the login account lives in the `versora_pgadmin_data` volume and is created only once. Remove that volume using the commands in the pgAdmin section, then run `up.ps1` again. PostgreSQL data is not affected.

**`password authentication failed`** — the role passwords in the machine env file changed after the cluster was provisioned. Run `provision.ps1` again, then refresh the worktree `.env`.

**Permission denied for another worktree's database** — this is the intended isolation. Do not grant cross-database access; fix the connection string.

**Health check never becomes healthy** — run `.\scripts\db\status.ps1`, then inspect logs with `docker compose --env-file "$env:USERPROFILE\.versora\db.env" -f infra\compose.yaml logs postgres`. The first start runs `initdb` and can take longer than later starts.

**Backup file missing on the host** — verify Docker Desktop file sharing for the user profile drive and that `%USERPROFILE%\.versora\backups` exists. As a fallback, run `docker compose --env-file "$env:USERPROFILE\.versora\db.env" -f infra\compose.yaml cp versora-postgres-1:/backups/<file> <host-path>`.

## Security model

- Published on `127.0.0.1` only; PostgreSQL listens on all interfaces inside the container because Docker port forwarding requires it.
- Host connections use SCRAM-SHA-256. The container's local Unix socket uses trust authentication; that boundary is the single-tenant container, not the host.
- Application roles are database owners but never superusers, mirroring managed PostgreSQL.
- `CONNECT` is revoked from `PUBLIC`; roles cannot open peer databases.
- pgAdmin publishes `127.0.0.1:5050` only, uses plain HTTP, and connects as the bootstrap superuser. It is a local development tool with privileged access, not a production component.
- Credentials live in `%USERPROFILE%\.versora\db.env` and each worktree's gitignored `.env`; tracked files contain placeholders only. Protection relies on the Windows user-profile ACL; no additional ACL hardening is applied.
- There is no TLS on loopback. Production connections require TLS from the managed provider.
- The image is pinned by tag and OCI index digest. Security updates require a deliberate digest bump.

## Future containerisation

The database is ready for an API container on the same Compose network: use the service name `postgres` and port `5432` inside the network, keep `127.0.0.1:5433` for host tools. The API task must add `/healthz` and `/readyz`, read configuration only from the environment, handle `SIGTERM` with graceful shutdown, and keep processing workers stateless. Production should replace this local stack with a managed or otherwise hardened PostgreSQL service that provides pgvector. pgAdmin is development-only and is not part of the production topology.
