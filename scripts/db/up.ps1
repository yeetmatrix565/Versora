[CmdletBinding()]
param(
    [switch]$SkipProvision
)

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$port = Get-EnvValue $values 'VERSORA_DB_PORT'
Assert-PortNumber $port
$superuserPassword = Get-EnvValue $values 'POSTGRES_SUPERUSER_PASSWORD'
Assert-UrlSafeSecret $superuserPassword 'POSTGRES_SUPERUSER_PASSWORD'
foreach ($worktree in Get-WorktreeNames) {
    Get-WorktreePassword -Values $values -Worktree $worktree | Out-Null
}

Assert-DockerEngine
Get-BackupDirectory | Out-Null

Invoke-Compose -Arguments @('up', '-d', '--wait', '--wait-timeout', '180')
$containerId = Wait-ContainerHealthy
Write-Host "PostgreSQL is healthy (container $($containerId.Substring(0, [Math]::Min(12, $containerId.Length))))."

if (-not $SkipProvision) {
    & (Join-Path $PSScriptRoot 'provision.ps1')
}

& (Join-Path $PSScriptRoot 'status.ps1')
