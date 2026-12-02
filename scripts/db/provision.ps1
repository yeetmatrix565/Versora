[CmdletBinding()]
param()

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$null = Get-EnvValue $values 'VERSORA_DB_PROJECT'
$null = Get-EnvValue $values 'VERSORA_DB_VOLUME'
$port = Get-EnvValue $values 'VERSORA_DB_PORT'
Assert-PortNumber $port
$superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
$superuserPassword = Get-EnvValue $values 'POSTGRES_SUPERUSER_PASSWORD'
Assert-UrlSafeSecret $superuserPassword 'POSTGRES_SUPERUSER_PASSWORD'

Assert-DockerEngine
$containerId = (Invoke-Compose -Arguments @('ps', '-q', 'postgres') -Capture).Output.Trim()
if ([string]::IsNullOrWhiteSpace($containerId)) {
    throw 'PostgreSQL is not running. Run scripts\db\up.ps1 first.'
}
$null = Wait-ContainerHealthy

foreach ($worktree in Get-WorktreeNames) {
    $role = Get-WorktreeRole $worktree
    $password = Get-WorktreePassword -Values $values -Worktree $worktree

    $roleExists = (Invoke-BootstrapQuery "SELECT count(*) FROM pg_roles WHERE rolname = '$role'") -eq '1'
    if (-not $roleExists) {
        Invoke-BootstrapSql "CREATE ROLE $role LOGIN PASSWORD '$password' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;"
        Write-Host "  created role $role"
    }
    Invoke-BootstrapSql "ALTER ROLE $role WITH LOGIN PASSWORD '$password' NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;"

    foreach ($isTest in @($false, $true)) {
        $database = Get-WorktreeDatabase -Worktree $worktree -Test:$isTest
        $databaseExists = (Invoke-BootstrapQuery "SELECT count(*) FROM pg_database WHERE datname = '$database'") -eq '1'
        if (-not $databaseExists) {
            Invoke-BootstrapSql "CREATE DATABASE $database OWNER $role ENCODING 'UTF8' TEMPLATE template0;"
            Write-Host "  created database $database"
        }

        $databaseSql = @"
ALTER DATABASE $database OWNER TO $role;
REVOKE ALL ON DATABASE $database FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE $database TO $role;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
CREATE EXTENSION IF NOT EXISTS vector;
"@
        Invoke-BootstrapSql -Database $database -Sql $databaseSql
    }
}

Invoke-BootstrapSql "REVOKE ALL ON DATABASE postgres FROM PUBLIC;"

Write-Host 'Provisioned PostgreSQL roles, databases and pgvector extensions:'
foreach ($worktree in Get-WorktreeNames) {
    $dev = Get-WorktreeDatabase -Worktree $worktree
    $test = Get-WorktreeDatabase -Worktree $worktree -Test
    Write-Host ("  {0,-9} {1,-22} {2}" -f $worktree, $dev, $test)
}
Write-Host "Superuser '$superuser' is reserved for provisioning, backup and restore."
