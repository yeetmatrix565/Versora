[CmdletBinding()]
param(
    [switch]$SkipProvision
)

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$port = Get-EnvValue $values 'VERSORA_DB_PORT'
Assert-PortNumber $port
$pgadminPort = Get-EnvValue $values 'VERSORA_PGADMIN_PORT'
Assert-PortNumber $pgadminPort
if ($pgadminPort -eq $port) {
    throw 'VERSORA_PGADMIN_PORT must differ from VERSORA_DB_PORT.'
}
$pgadminEmail = Get-EnvValue $values 'PGADMIN_DEFAULT_EMAIL'
if ($pgadminEmail -notmatch '^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$' -or $pgadminEmail -match '\.(local|localhost|invalid|test)$') {
    throw 'PGADMIN_DEFAULT_EMAIL must be a normal email address; pgAdmin rejects special-use domains such as .local.'
}
$pgadminPassword = Get-EnvValue $values 'PGADMIN_DEFAULT_PASSWORD'
Assert-UrlSafeSecret $pgadminPassword 'PGADMIN_DEFAULT_PASSWORD'
$pgadminDirectory = Get-EnvValue $values 'VERSORA_PGADMIN_DIR'
if (-not [System.IO.Path]::IsPathRooted($pgadminDirectory)) {
    throw 'VERSORA_PGADMIN_DIR must be an absolute path.'
}
$null = Get-EnvValue $values 'VERSORA_PGADMIN_VOLUME'
$superuserPassword = Get-EnvValue $values 'POSTGRES_SUPERUSER_PASSWORD'
Assert-UrlSafeSecret $superuserPassword 'POSTGRES_SUPERUSER_PASSWORD'
foreach ($worktree in Get-WorktreeNames) {
    Get-WorktreePassword -Values $values -Worktree $worktree | Out-Null
}

Assert-DockerEngine
Get-BackupDirectory | Out-Null
Write-PgAdminConfig

Invoke-Compose -Arguments @('up', '-d', '--wait', '--wait-timeout', '180')
$containerId = Wait-ContainerHealthy
Write-Host "PostgreSQL is healthy (container $($containerId.Substring(0, [Math]::Min(12, $containerId.Length))))."
Write-Host ("pgAdmin: http://127.0.0.1:{0}/ (login {1})" -f $pgadminPort, $pgadminEmail)

if (-not $SkipProvision) {
    & (Join-Path $PSScriptRoot 'provision.ps1')
}

& (Join-Path $PSScriptRoot 'status.ps1')
