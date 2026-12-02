[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('main', 'codex', 'opencode', 'mistral')]
    [string]$Worktree,
    [switch]$Test,
    [string]$OutDirectory
)

. "$PSScriptRoot\_common.ps1"

Assert-DockerEngine
$database = Get-WorktreeDatabase -Worktree $Worktree -Test:$Test
if ([string]::IsNullOrWhiteSpace($OutDirectory)) {
    $OutDirectory = Get-BackupDirectory
}

$result = New-DatabaseBackup -Database $database -OutDirectory $OutDirectory
Write-Host ("Backup written: {0} ({1:N0} KB)" -f $result.HostPath, ($result.SizeBytes / 1KB))
