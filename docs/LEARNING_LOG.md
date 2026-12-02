# Versora learning log

Cumulative record of engineering concepts used in implemented work. Each entry names the concept, where it is used, and why it was appropriate. This is a learning registry, not a tutorial.

## 2026-12-02 - Docker and database foundation

### Declarative local infrastructure with Docker Compose

- **What:** A versioned YAML file declares the database image, port, volume, health check and hardening options.
- **Where:** `infra/compose.yaml`, driven by `scripts/db/up.ps1` and `down.ps1`.
- **Why:** Every worktree starts the same PostgreSQL 18 and pgvector 0.8.7 environment with one command instead of relying on a manually configured host installation.

### OCI image index digest pinning

- **What:** The image is referenced by tag and by the digest of its multi-architecture OCI index.
- **Where:** `infra/compose.yaml`.
- **Why:** A tag can move; the digest makes the exact image content reproducible across machines and CPU architectures. Refreshing the digest becomes a deliberate security-update action.

### Named volumes versus bind mounts

- **What:** Database files live in the named volume `versora_pgdata`; backups use a bind mount to a machine-level directory.
- **Where:** `infra/compose.yaml`, `scripts/db/_common.ps1` (`Get-BackupDirectory`, `New-DatabaseBackup`).
- **Why:** Named volumes are managed by Docker and survive container recreation. Bind mounts are appropriate for backup files that must be visible on the host. PostgreSQL 18 uses `/var/lib/postgresql` as its volume root, not the pre-18 `/var/lib/postgresql/data`.

### Container health checks

- **What:** `pg_isready` runs inside the container on an interval with a start period and retry budget.
- **Where:** `infra/compose.yaml`, `scripts/db/_common.ps1` (`Wait-ContainerHealthy`).
- **Why:** A started container is not necessarily a ready database. Scripts and future API services can depend on a verified readiness signal instead of sleeping.

### Least privilege and non-superuser application roles

- **What:** Four login roles are created with `NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS`; only `versora_bootstrap` is a superuser.
- **Where:** `scripts/db/provision.ps1`, verified in `scripts/db/verify.ps1`.
- **Why:** The application must not depend on privileges that managed PostgreSQL will not grant. Extension installation stays an administrative action.

### Database-level authorization with `CONNECT`

- **What:** `REVOKE ALL ON DATABASE ... FROM PUBLIC` followed by an explicit `GRANT CONNECT, TEMPORARY` to the owning role.
- **Where:** `scripts/db/provision.ps1`, `reset-test-db.ps1`.
- **Why:** A role can authenticate but still be denied a peer database at connection time. This provides worktree isolation without running four database containers.

### SCRAM-SHA-256 over TCP versus local socket trust

- **What:** Host connections require SCRAM; the container's Unix socket uses trust.
- **Where:** `infra/compose.yaml` (`POSTGRES_INITDB_ARGS`), verified through `pg_hba_file_rules` in `verify.ps1`.
- **Why:** The trust boundary is the single-tenant container. Host traffic is never unauthenticated, and no password was needed for administrative `psql` commands inside the container.

### Idempotent provisioning

- **What:** Provisioning checks catalog state before creating roles and databases, then applies ownership, grants and extensions every run.
- **Where:** `scripts/db/provision.ps1`, `scripts/db/reset-test-db.ps1`.
- **Why:** Re-running setup repairs drift and is safe. It also makes the environment reproducible after a role password rotation or a partially failed run.

### Environment-based configuration and secrets outside version control

- **What:** Database settings and generated passwords live in `%USERPROFILE%\.versora\db.env`; each worktree's `.env` contains only its own URLs; tracked examples contain placeholders.
- **Where:** `infra/db.env.example`, `scripts/db/init-env.ps1`, `use.ps1`, `show-url.ps1`.
- **Why:** One machine-level source avoids four drifting password copies, and Git never sees a real credential.

### psql stdin for secrets, argv for non-secrets

- **What:** SQL containing role passwords is piped to `psql` over stdin; the client process arguments contain only database and user names.
- **Where:** `scripts/db/_common.ps1` (`Invoke-BootstrapSql`, `Invoke-TcpPsql`).
- **Why:** Process arguments are visible to other local processes and often logged. Stdin keeps credentials out of that surface. The host `psql` path uses `PGPASSWORD` in the process environment rather than an argument.

### PostgreSQL custom-format backup and restore

- **What:** `pg_dump -Fc` writes a binary archive; `pg_restore --clean --if-exists --exit-on-error` restores it.
- **Where:** `scripts/db/_common.ps1` (`New-DatabaseBackup`, `Restore-DatabaseBackup`), `backup.ps1`, `restore.ps1`.
- **Why:** The custom format preserves ownership and object structure, supports selective restore, and avoids PowerShell text redirection corrupting binary output.

### PowerShell native-command exit codes and redirected stderr

- **What:** Native tools are checked with `$LASTEXITCODE`; redirected stderr is captured with `$ErrorActionPreference = 'Continue'`.
- **Where:** `scripts/db/_common.ps1` (`Invoke-Compose`, `Invoke-BootstrapSql`, `Invoke-BootstrapQuery`, `Invoke-TcpPsql`).
- **Why:** In PowerShell 5.1, `2>&1` can turn a native stderr line into a terminating `ErrorRecord` under `Stop`. Restoring the preference after the call keeps expected failures (for example a denied database connection) inspectable instead of aborting the verification run.

### Loopback-only port publishing

- **What:** Docker publishes `127.0.0.1:5433`; the container listens on all interfaces internally.
- **Where:** `infra/compose.yaml`, verified with `Get-NetTCPConnection` in `verify.ps1`.
- **Why:** Docker port forwarding needs the container-side listener, while the host binding is the actual exposure boundary. Binding to loopback prevents access from the local network.

### pgvector extension and vector distance queries

- **What:** The `vector` extension is installed per database, and the verification inserts a `vector(3)` column and computes an L2 distance.
- **Where:** `scripts/db/provision.ps1`, `scripts/db/verify.ps1`.
- **Why:** Confirms that the extension is present in every database and usable by the non-superuser application role, which is the prerequisite for embedding storage and similarity search.

### Preloaded administration UI with a server definition file

- **What:** pgAdmin starts with a generated `servers.json` that defines the `Versora (Docker)` server.
- **Where:** `scripts/db/_common.ps1` (`Write-PgAdminConfig`), `infra/compose.yaml` (`PGADMIN_SERVER_JSON_FILE`, `PGADMIN_REPLACE_SERVERS_ON_STARTUP`).
- **Why:** The database is reachable in the UI without manual setup, and the definition is regenerated from environment configuration rather than stored by hand. Server definitions load only on first launch unless replacement is enabled, so the stack opts into declarative replacement.

### `.pgpass` and `PGPASS_FILE` for imported servers

- **What:** The bootstrap password is supplied through a generated pgpass file, not through `servers.json`.
- **Where:** `scripts/db/_common.ps1` (`Write-PgAdminConfig`), `infra/compose.yaml` (`PGPASS_FILE`), `scripts/db/verify.ps1`.
- **Why:** pgAdmin cannot import password fields from server definitions. The entrypoint copies the mounted pgpass file into the pgAdmin user's storage directory, where libpq can use it. The password stays outside tracked files and out of the JSON definition.

### Health-gated sidecar startup

- **What:** Compose starts pgAdmin only after PostgreSQL reports healthy, and `up --wait` waits for pgAdmin's own HTTP health check.
- **Where:** `infra/compose.yaml` (`depends_on`, `healthcheck`), `scripts/db/up.ps1`.
- **Why:** pgAdmin performs database initialization and server import at startup. Ordering and a health gate prevent the UI from being announced before it is usable.

### Unprivileged container port under `no-new-privileges`

- **What:** pgAdmin listens on port `8080` inside the container instead of the default port `80`.
- **Where:** `infra/compose.yaml` (`PGADMIN_LISTEN_PORT`).
- **Why:** `no-new-privileges` strips the capability needed to bind a privileged port. Keeping the web server above 1024 preserves the hardening option without running the container as root.

### Admin tool as a separate container

- **What:** pgAdmin runs as its own service on the shared Compose network with its own named volume.
- **Where:** `infra/compose.yaml`, `scripts/db/status.ps1`, `scripts/db/down.ps1`.
- **Why:** The UI is isolated from the database process, can be replaced independently, and communicates over the service name `postgres` rather than a host port. It remains a development-only component.
