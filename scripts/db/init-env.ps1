[CmdletBinding()]
param(
    [string]$Path,
    [switch]$Force
)

. "$PSScriptRoot\_common.ps1"

if ([string]::IsNullOrWhiteSpace($Path)) {
    $Path = Get-DbEnvPath
}

$template = Join-Path (Get-RepoRoot) 'infra\db.env.example'
if (-not (Test-Path -LiteralPath $template)) {
    throw "Database environment template not found: $template"
}

if ((Test-Path -LiteralPath $Path) -and -not $Force) {
    Write-Host "Database environment already exists: $Path"
    Write-Host 'Use -Force to rotate every password (then re-run provision and update worktree .env files).'
    return
}

$lines = Get-Content -LiteralPath $template
$backupDirectory = (Join-Path $env:USERPROFILE '.versora\backups').Replace('\', '/')
$pgadminDirectory = (Join-Path $env:USERPROFILE '.versora\pgadmin').Replace('\', '/')
$result = foreach ($line in $lines) {
    if ($line -match '^(?<key>[A-Z0-9_]+_PASSWORD)=') {
        $key = $Matches['key']
        $key + '=' + (New-UrlSafeSecret)
    }
    elseif ($line -match '^VERSORA_DB_BACKUP_DIR=') {
        'VERSORA_DB_BACKUP_DIR=' + $backupDirectory
    }
    elseif ($line -match '^VERSORA_PGADMIN_DIR=') {
        'VERSORA_PGADMIN_DIR=' + $pgadminDirectory
    }
    else {
        $line
    }
}

$directory = Split-Path -Parent $Path
if (-not (Test-Path -LiteralPath $directory)) {
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
}

[System.IO.File]::WriteAllText($Path, (($result -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Created database environment: $Path"
Write-Host 'Next: .\scripts\db\up.ps1'
