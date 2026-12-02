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

Write-Warning 'These values contain a secret. Do not commit them or paste them into chat.'
Write-Output "# $Worktree"
Write-Output ('DATABASE_URL=' + $databaseUrl)
Write-Output ('TEST_DATABASE_URL=' + $testDatabaseUrl)
