[CmdletBinding()]
param(
    [ValidateSet('main', 'codex', 'opencode', 'mistral')]
    [string]$Worktree = 'main',
    [switch]$Test,
    [switch]$Bootstrap,
    [string]$Database,
    [string]$Command
)

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
Assert-DockerEngine

if ($Bootstrap) {
    $user = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    if ([string]::IsNullOrWhiteSpace($Database)) {
        $Database = 'postgres'
    }
}
else {
    $user = Get-WorktreeRole $Worktree
    if ([string]::IsNullOrWhiteSpace($Database)) {
        $Database = Get-WorktreeDatabase -Worktree $Worktree -Test:$Test
    }
}

$arguments = @('exec')
if (-not [string]::IsNullOrWhiteSpace($Command)) {
    $arguments += '-T'
}
$arguments += @('postgres', 'psql', '-X', '-U', $user, '-d', $Database)
if (-not [string]::IsNullOrWhiteSpace($Command)) {
    $arguments += @('-c', $Command)
}

Invoke-Compose -Arguments $arguments
