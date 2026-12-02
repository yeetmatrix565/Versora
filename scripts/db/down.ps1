[CmdletBinding()]
param(
    [switch]$Volumes,
    [switch]$Force
)

. "$PSScriptRoot\_common.ps1"

Assert-DockerEngine

if ($Volumes) {
    if (-not $Force) {
        throw 'Refusing to delete the shared database volume without -Force. This destroys every worktree database.'
    }
    $values = Read-DbEnv
    $project = Get-EnvValue $values 'VERSORA_DB_PROJECT'
    $volume = Get-EnvValue $values 'VERSORA_DB_VOLUME'
    $pgadminVolume = Get-EnvValue $values 'VERSORA_PGADMIN_VOLUME'
    Write-Warning "Deleting volumes '$volume' and '$pgadminVolume' from Compose project '$project'. All database and pgAdmin data in that cluster will be lost."
    Invoke-Compose -Arguments @('down', '-v', '--remove-orphans')
    Write-Host 'Stack stopped and volume removed.'
    return
}

Invoke-Compose -Arguments @('down')
Write-Host 'Stack stopped. The database volume is preserved.'
