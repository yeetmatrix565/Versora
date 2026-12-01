# Run from the VS Code PowerShell terminal after reviewing the foundation files.
$ErrorActionPreference = 'Stop'
function Invoke-GitChecked {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "Git failed: $($args[0])" }
}

Push-Location $PSScriptRoot
try {
    $files = @('README.md', 'requirements.txt', '.gitignore', '.env.example', 'setup-worktrees.ps1')
    if (-not (Test-Path -LiteralPath .git)) {
        $ancestor = (Get-Item -LiteralPath $PSScriptRoot).Parent
        while ($null -ne $ancestor) {
            if (Test-Path -LiteralPath (Join-Path $ancestor.FullName '.git')) {
                throw "Versora is inside another repository at $($ancestor.FullName)."
            }
            $ancestor = $ancestor.Parent
        }
        Invoke-GitChecked init -b main
    }
    if ((Invoke-GitChecked symbolic-ref --short HEAD) -ne 'main') { throw 'Open the main checkout first.' }
    git rev-parse --verify --quiet HEAD | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Invoke-GitChecked var GIT_AUTHOR_IDENT | Out-Null
        $staged = @(Invoke-GitChecked diff --cached --name-only)
        if (@($staged | Where-Object { $_ -notin $files }).Count) { throw 'Unrelated files are staged. Review them before continuing.' }
        Invoke-GitChecked add -- $files
        Invoke-GitChecked commit -m 'Initialize Versora development foundation' -- $files
    }
    $baseline = Invoke-GitChecked rev-parse HEAD
    if (Invoke-GitChecked status --porcelain -- $files) { throw 'Review and commit the pending foundation changes first.' }
    $parent = Split-Path $PSScriptRoot -Parent
    $pending = @()
    foreach ($agent in 'codex','opencode','mistral') {
        $path = Join-Path $parent "versora-$agent"
        $branch = "agent/$agent-foundation"
        if (Test-Path -LiteralPath $path) {
            $registered = @(Invoke-GitChecked worktree list --porcelain) -contains ('worktree ' + $path.Replace('\','/'))
            if (-not $registered) { throw "Conflicting directory: $path" }
            if ((Invoke-GitChecked -C $path branch --show-current) -ne $branch) { throw "Unexpected branch at $path" }
            Invoke-GitChecked -C $path merge-base --is-ancestor $baseline HEAD
            continue
        }
        if (Invoke-GitChecked branch --list $branch) { throw "Branch already exists: $branch" }
        $pending += @{ Path = $path; Branch = $branch }
    }
    foreach ($item in $pending) {
        Invoke-GitChecked worktree add -b $item.Branch $item.Path $baseline
    }
    Invoke-GitChecked worktree list
} finally {
    Pop-Location
}
