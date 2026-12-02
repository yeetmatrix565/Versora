[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('main', 'codex', 'opencode', 'mistral')]
    [string]$Worktree
)

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$databaseUrl = Get-DatabaseUrl -Values $values -Worktree $Worktree
$testDatabaseUrl = Get-DatabaseUrl -Values $values -Worktree $Worktree -Test
$envPath = Join-Path (Get-RepoRoot) '.env'

$entries = [ordered]@{
    DATABASE_URL      = $databaseUrl
    TEST_DATABASE_URL = $testDatabaseUrl
}
Set-EnvFileValues -Path $envPath -Values $entries

Write-Host "Updated $envPath for worktree '$Worktree'."
Write-Host 'The file is gitignored and now contains database credentials; do not commit or paste it.'
