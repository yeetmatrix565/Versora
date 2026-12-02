[CmdletBinding()]
param()

. "$PSScriptRoot\_common.ps1"

$envPath = Get-DbEnvPath
if (-not (Test-Path -LiteralPath $envPath)) {
    Write-Host "Database environment not found: $envPath"
    Write-Host 'Run .\scripts\db\init-env.ps1 first.'
    exit 1
}

$values = Read-DbEnv
$port = Get-EnvValue $values 'VERSORA_DB_PORT'
$volume = Get-EnvValue $values 'VERSORA_DB_VOLUME'
$backupDirectory = Get-EnvValue $values 'VERSORA_DB_BACKUP_DIR'
$healthy = $true

Assert-DockerEngine

$containerId = (Invoke-Compose -Arguments @('ps', '-q', 'postgres') -Capture).Output.Trim()
if ([string]::IsNullOrWhiteSpace($containerId)) {
    Write-Host 'PostgreSQL is not running.'
    Write-Host 'Run .\scripts\db\up.ps1 to start it.'
    exit 1
}

$docker = Resolve-DockerCli
$health = (& $docker inspect --format '{{.State.Health.Status}}' $containerId).Trim()
$image = (& $docker inspect --format '{{.Config.Image}}' $containerId).Trim()
$startedAt = (& $docker inspect --format '{{.State.StartedAt}}' $containerId).Trim()

Invoke-Compose -Arguments @('ps')
Write-Host ''
Write-Host "Health   : $health"
Write-Host "Image    : $image"
Write-Host "Started  : $startedAt"
if ($health -ne 'healthy') {
    $healthy = $false
}

$previousPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $mountPoint = & $docker volume inspect --format '{{.Mountpoint}}' $volume 2>$null
    $volumeExitCode = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $previousPreference
}
if ($volumeExitCode -eq 0) {
    Write-Host ("Volume   : {0} ({1})" -f $volume, ($mountPoint -join '').Trim())
}
else {
    Write-Host "Volume   : $volume missing"
    $healthy = $false
}
Write-Host "Backups  : $backupDirectory"

$listeners = @(Get-NetTCPConnection -LocalPort ([int]$port) -State Listen -ErrorAction SilentlyContinue)
$addresses = @($listeners | Select-Object -ExpandProperty LocalAddress -Unique)
if ($listeners.Count -eq 0) {
    Write-Host "Port     : $port has no listener"
    $healthy = $false
}
else {
    $nonLoopback = @($addresses | Where-Object { $_ -notin @('127.0.0.1', '::1') })
    Write-Host ("Port     : {0} on {1}" -f $port, ($addresses -join ', '))
    if ($nonLoopback.Count -gt 0) {
        Write-Host '           WARNING: the port is exposed beyond loopback.'
        $healthy = $false
    }
}

$databases = @((Invoke-BootstrapQuery "SELECT datname FROM pg_database WHERE datname LIKE 'versora_%' ORDER BY datname") -split "`n" | Where-Object { $_.Trim().Length -gt 0 })
if ($databases.Count -eq 0) {
    Write-Host 'Databases: none provisioned'
    $healthy = $false
}
else {
    Write-Host 'Databases:'
    foreach ($database in $databases) {
        $summary = Invoke-BootstrapQuery -Database $database.Trim() -Sql "SELECT current_setting('server_version') || '|' || COALESCE((SELECT extversion FROM pg_extension WHERE extname = 'vector'), 'no-vector')"
        $parts = $summary -split '\|'
        Write-Host ("  {0,-26} PostgreSQL {1} / pgvector {2}" -f $database.Trim(), $parts[0], $parts[1])
    }
}

Write-Host ''
Write-Host 'Worktree credentials: .\scripts\db\show-url.ps1 -Worktree <main|codex|opencode|mistral>'
Write-Host 'Full verification   : .\scripts\db\verify.ps1'

if (-not $healthy) {
    exit 1
}
