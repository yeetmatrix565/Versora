[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('main', 'codex', 'opencode', 'mistral')]
    [string]$Worktree,
    [switch]$Test,
    [Parameter(Mandatory = $true)]
    [string]$File,
    [switch]$Force
)

. "$PSScriptRoot\_common.ps1"

Assert-DockerEngine
$database = Get-WorktreeDatabase -Worktree $Worktree -Test:$Test
$backupDirectory = Get-BackupDirectory
$fileName = if (Test-Path -LiteralPath $File) { Split-Path -Leaf (Resolve-Path -LiteralPath $File).Path } else { $File }
$fullPath = Join-Path $backupDirectory $fileName
if (-not (Test-Path -LiteralPath $fullPath)) {
    throw "Backup not found in $backupDirectory : $fileName"
}

Write-Warning "Restoring '$fileName' into '$database' with --clean. Existing objects in that database will be replaced."
Restore-DatabaseBackup -Database $database -FileName $fileName -Force:$Force
Write-Host "Restored '$fileName' into '$database'."
