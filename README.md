# Versora

Versora is a local-first creative intelligence workspace for creators and video editors.

The project is in engineering preparation. The main branch is the integration branch.
Codex, OpenCode and Mistral Vibe each use a separate Git worktree based on the same initial commit.

## Local infrastructure

PostgreSQL 18 with pgvector 0.8.7 runs in Docker Compose and is shared by every worktree. Each worktree gets its own database and non-superuser role.

First-time setup:

```powershell
.\scripts\db\init-env.ps1   # writes %USERPROFILE%\.versora\db.env
.\scripts\db\up.ps1         # starts PostgreSQL and provisions roles/databases
.\scripts\db\use.ps1 -Worktree opencode
```

Full runbook: `docs/DATABASE.md`. Architecture decision: `docs/adr/0001-local-database-foundation.md`.
