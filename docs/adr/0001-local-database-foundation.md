# ADR 0001: Local PostgreSQL and pgvector topology

- Status: Accepted
- Date: 2026-12-02

## Context

Versora needs PostgreSQL with pgvector for every Git worktree: main, Codex, OpenCode and Mistral. The worktrees are separate directories on one Windows machine and share one Docker Desktop installation.

The host already runs native PostgreSQL 18.4 on `0.0.0.0:5432`. It does not have pgvector installed. Reproducibility, database isolation and a production-like privilege model are required before application code starts using a database.

## Decision

Use one Docker Compose PostgreSQL cluster with pgvector, pinned to `pgvector/pgvector:0.8.7-pg18-bookworm` and the OCI index digest `sha256:38681dc6eaf55308e2a4c6de392d131652dcfac70e1263e35cd9b5ea3fe39782`.

- One named volume, `versora_pgdata`, mounted at `/var/lib/postgresql` (the PostgreSQL 18 volume location).
- One machine-level backup directory, `%USERPROFILE%\.versora\backups`, mounted at `/backups` so every checkout writes to the same place.
- One published port, `127.0.0.1:5433`, because native PostgreSQL owns `5432`.
- One superuser, `versora_bootstrap`, reserved for provisioning, inspection, backup and restore.
- Four non-superuser login roles, one per worktree, each owning a dev database and a test database.
- `CONNECT` revoked from `PUBLIC` on all application databases.
- pgvector created per database by the bootstrap role.
- Idempotent provisioning driven from a machine-level env file at `%USERPROFILE%\.versora\db.env`.
- A pinned pgAdmin 4 9.19.0 sidecar on `127.0.0.1:5050`, with a generated server definition and pgpass file, for local administration.
- PostgreSQL data is never exposed beyond loopback.

## Why

- The native installation cannot satisfy the pgvector requirement, and adding Windows extensions would still leave per-worktree provisioning and privilege isolation unresolved.
- One cluster is enough for one developer and three agents. Database-level grants provide the isolation the worktrees need without four containers, four ports, four volumes and four health checks.
- A pinned digest makes environment creation reproducible. The tag identifies the PostgreSQL and pgvector lines; the digest fixes the exact image content.
- The privilege model matches managed PostgreSQL: the application owns its database and runs migrations, while extension installation remains an administrative act. This catches accidental superuser dependencies before deployment.
- A machine-level env file prevents four drifting password copies across worktrees and keeps secrets out of Git by construction.
- A local pgAdmin sidecar gives a browser UI without manual server setup. It is pinned, loopback-only and preloaded with the Versora server, so every checkout gets the same administration experience.
- Loopback binding plus SCRAM over TCP satisfies "not publicly exposed" without adding TLS to a local-only service.

## Alternatives considered

**Native PostgreSQL plus pgvector on Windows.** Rejected: pgvector is not installed, Windows builds add toolchain risk, and per-worktree cluster management is worse than one controlled container.

**One container per worktree.** Rejected for now: four times the memory and operational surface for no isolation benefit that database grants do not provide. Reconsider if worktrees need different PostgreSQL or pgvector versions, or if one workload demonstrably interferes with another.

**Per-worktree `.env` files with independent passwords.** Rejected: four copies drift, provisioning would rewrite passwords used by other checkouts, and merge ordering would decide which copy is correct. A single machine-level file is the source of truth.

**Initdb scripts that create roles and databases on first boot.** Rejected: they run only on an empty volume, are awkward to change later, and encourage embedding secrets in tracked SQL. Provisioning is explicit and idempotent.

**Testcontainers or ephemeral clusters per test run.** Deferred until a CI system exists. The fixed per-worktree test database is sufficient for local development.

**Native pgAdmin installed with PostgreSQL 18.** Considered: it is installed and running on the development machine, but its configuration lives in a desktop SQLite database and is neither declarative nor shared across worktrees. It remains usable manually against `127.0.0.1:5433`; the sidecar is the reproducible default.

**Kubernetes, Redis or a connection pooler.** Rejected: no workload requires them yet.

## Consequences

Positive:

- Reproducible PostgreSQL 18.7 and pgvector 0.8.7 with one command.
- Worktree data isolated by database and role, with a verification matrix that proves it.
- Application code cannot accidentally depend on superuser rights.
- Backup and restore use PostgreSQL's native custom format with no text-encoding hazards.
- The same image and SQL work on Linux CI later.

Negative:

- One cluster is a shared failure domain; stopping it stops every worktree.
- All worktrees share one PostgreSQL major and one pgvector version.
- The 165 MB image and Docker Desktop's VM consume local resources.
- Digest pinning means security patches are deliberate manual updates.
- The machine-level env file is outside the repository, so a new machine needs `init-env.ps1`.
- Credential files rely on the Windows user-profile ACL rather than an explicit secret store.
- `down -v` is catastrophic for every worktree; scripts and documentation guard it.
- Parallel test workers in one worktree share a test database.
- Local connections are not encrypted because they never leave loopback.
- pgAdmin adds a 160 MB image and container memory, has bootstrap superuser access, and keeps its own settings volume; it is a development tool, not a production component.
- Docker Desktop licensing is assumed eligible for a small team; Docker Engine inside WSL is the fallback if that changes.

## Revisit when

- CI needs ephemeral, per-job databases; adopt Testcontainers or service containers.
- A worktree needs a different PostgreSQL or pgvector version; add an opt-in isolated service instead of changing the shared cluster.
- A browser administration UI is no longer needed; remove the pgAdmin service or put it behind an opt-in Compose profile.
- The team grows beyond one machine or remote development starts; move to a shared development database with TLS and per-developer credentials.
- Production deployment starts; replace the local stack with a managed or otherwise hardened PostgreSQL service, keeping the same extension and non-superuser model.
- Backup retention or compliance requirements appear; add encrypted, scheduled backups.

## Verification

The implementation is verified by `scripts\db\verify.ps1`: health, PostgreSQL 18 line, UTF8, SCRAM, pgvector version and distance, role attributes, the full isolation matrix, pgAdmin health and preloaded-server connectivity, loopback binding, volume existence, restart/recreation persistence, a dump/drop/restore round trip, test database reset, and secret hygiene checks.
