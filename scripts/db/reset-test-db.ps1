[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('main', 'codex', 'opencode', 'mistral')]
    [string]$Worktree
)

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$null = Get-EnvValue $values 'VERSORA_DB_PROJECT'
Assert-DockerEngine

$database = Get-WorktreeDatabase -Worktree $Worktree -Test
$role = Get-WorktreeRole $Worktree
Assert-TestDatabaseName $database

$containerId = (Invoke-Compose -Arguments @('ps', '-q', 'postgres') -Capture).Output.Trim()
if ([string]::IsNullOrWhiteSpace($containerId)) {
    throw 'PostgreSQL is not running. Run scripts\db\up.ps1 first.'
}
$null = Wait-ContainerHealthy

Invoke-BootstrapSql "DROP DATABASE IF EXISTS $database WITH (FORCE);"
Invoke-BootstrapSql "CREATE DATABASE $database OWNER $role ENCODING 'UTF8' TEMPLATE template0;"

$databaseSql = @"
ALTER DATABASE $database OWNER TO $role;
REVOKE ALL ON DATABASE $database FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE $database TO $role;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
CREATE EXTENSION IF NOT EXISTS vector;
"@
Invoke-BootstrapSql -Database $database -Sql $databaseSql

Write-Host "Recreated empty test database '$database' owned by '$role'."
