Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-RepoRoot {
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
}

function Get-DbEnvPath {
    if (-not [string]::IsNullOrWhiteSpace($env:VERSORA_DB_ENV)) {
        return [System.IO.Path]::GetFullPath($env:VERSORA_DB_ENV)
    }
    return (Join-Path $env:USERPROFILE '.versora\db.env')
}

function Resolve-DockerCli {
    $command = Get-Command docker -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        $docker = $command.Source
    }
    else {
        $candidates = @(
            (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\resources\bin\docker.exe'),
            'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
        )
        $docker = $null
        foreach ($candidate in $candidates) {
            if (Test-Path -LiteralPath $candidate) {
                $docker = $candidate
                break
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($docker)) {
        throw 'Docker CLI not found. Install Docker Desktop and start it, or add its resources\bin directory to PATH.'
    }
    $binDirectory = Split-Path -Parent $docker
    if (($env:PATH -split ';') -notcontains $binDirectory) {
        $env:PATH = $binDirectory + ';' + $env:PATH
    }
    return $docker
}

function Resolve-PsqlCli {
    $command = Get-Command psql -ErrorAction SilentlyContinue
    if ($null -ne $command -and -not [string]::IsNullOrWhiteSpace($command.Source)) {
        return $command.Source
    }
    $candidates = @(Get-ChildItem -Path 'C:\Program Files\PostgreSQL\*\bin\psql.exe' -ErrorAction SilentlyContinue)
    if ($candidates.Count -gt 0) {
        return ($candidates | Sort-Object FullName -Descending | Select-Object -First 1).FullName
    }
    return $null
}

function Assert-DockerEngine {
    $docker = Resolve-DockerCli
    & $docker info --format '{{.ServerVersion}}' *> $null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker engine is not running. Start Docker Desktop and wait until the engine reports ready.'
    }
    & $docker compose version *> $null
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker Compose is not available through this Docker CLI.'
    }
}

function Read-DbEnv {
    param([string]$Path = (Get-DbEnvPath))
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Database environment file not found: $Path. Run scripts\db\init-env.ps1 first."
    }
    $values = @{}
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $Path) {
        $lineNumber++
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) {
            continue
        }
        $separator = $trimmed.IndexOf('=')
        if ($separator -lt 1) {
            throw "Invalid line $lineNumber in $Path."
        }
        $key = $trimmed.Substring(0, $separator).Trim()
        $value = $trimmed.Substring($separator + 1).Trim()
        if ($value.Length -ge 2) {
            if (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'"))) {
                $value = $value.Substring(1, $value.Length - 2)
            }
        }
        if ($values.ContainsKey($key)) {
            throw "Duplicate key '$key' in $Path."
        }
        $values[$key] = $value
    }
    return $values
}

function Get-EnvValue {
    param(
        [hashtable]$Values,
        [string]$Key
    )
    if (-not $Values.ContainsKey($Key)) {
        throw "Missing $Key in the database environment. Re-run scripts\db\init-env.ps1 or update the file."
    }
    $value = [string]$Values[$Key]
    if ([string]::IsNullOrWhiteSpace($value) -or $value.StartsWith('CHANGE_ME')) {
        throw "$Key is not configured."
    }
    return $value
}

function Assert-UrlSafeSecret {
    param(
        [string]$Value,
        [string]$Name
    )
    if ($Value -notmatch '^[A-Za-z0-9_-]{24,128}$') {
        throw "$Name must be 24-128 URL-safe characters (A-Z, a-z, 0-9, underscore, hyphen)."
    }
}

function Assert-PortNumber {
    param([string]$Value)
    $number = 0
    if (-not [int]::TryParse($Value, [ref]$number) -or $number -lt 1024 -or $number -gt 65535) {
        throw "VERSORA_DB_PORT must be an integer between 1024 and 65535."
    }
}

function Get-WorktreeNames {
    return @('main', 'codex', 'opencode', 'mistral')
}

function Assert-WorktreeName {
    param([string]$Worktree)
    if ((Get-WorktreeNames) -notcontains $Worktree) {
        throw "Unknown worktree '$Worktree'. Expected one of: $((Get-WorktreeNames) -join ', ')."
    }
}

function Get-WorktreeDatabase {
    param(
        [string]$Worktree,
        [switch]$Test
    )
    Assert-WorktreeName $Worktree
    $database = 'versora_' + $Worktree
    if ($Test) {
        $database += '_test'
    }
    return $database
}

function Get-WorktreeRole {
    param([string]$Worktree)
    Assert-WorktreeName $Worktree
    return ('versora_' + $Worktree)
}

function Get-WorktreePassword {
    param(
        [hashtable]$Values,
        [string]$Worktree
    )
    Assert-WorktreeName $Worktree
    $key = 'VERSORA_{0}_PASSWORD' -f $Worktree.ToUpperInvariant()
    $password = Get-EnvValue $Values $key
    Assert-UrlSafeSecret $password $key
    return $password
}

function Get-DatabaseUrl {
    param(
        [hashtable]$Values,
        [string]$Worktree,
        [switch]$Test
    )
    $role = Get-WorktreeRole $Worktree
    $password = Get-WorktreePassword $Values $Worktree
    $port = Get-EnvValue $Values 'VERSORA_DB_PORT'
    $database = Get-WorktreeDatabase -Worktree $Worktree -Test:$Test
    return ('postgresql+psycopg://{0}:{1}@127.0.0.1:{2}/{3}' -f $role, $password, $port, $database)
}

function Invoke-Compose {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$Capture,
        [switch]$AllowFailure
    )
    $docker = Resolve-DockerCli
    $composeFile = Join-Path (Get-RepoRoot) 'infra\compose.yaml'
    $envFile = Get-DbEnvPath
    $commandArguments = @('compose', '--env-file', $envFile, '-f', $composeFile) + $Arguments

    if ($Capture) {
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $output = & $docker @commandArguments 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousPreference
        }
        if (-not $AllowFailure -and $exitCode -ne 0) {
            throw ("docker compose {0} failed with exit code {1}.{2}{3}" -f ($Arguments -join ' '), $exitCode, [Environment]::NewLine, ($output -join [Environment]::NewLine))
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            Output   = ($output -join [Environment]::NewLine)
        }
    }

    & $docker @commandArguments
    $exitCode = $LASTEXITCODE
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw ("docker compose {0} failed with exit code {1}." -f ($Arguments -join ' '), $exitCode)
    }
}

function Invoke-BootstrapSql {
    param(
        [Parameter(Mandatory = $true)][string]$Sql,
        [string]$Database = 'postgres',
        [switch]$Capture,
        [switch]$AllowFailure
    )
    $docker = Resolve-DockerCli
    $values = Read-DbEnv
    $superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    $composeFile = Join-Path (Get-RepoRoot) 'infra\compose.yaml'
    $envFile = Get-DbEnvPath
    $commandArguments = @(
        'compose', '--env-file', $envFile, '-f', $composeFile,
        'exec', '-T', 'postgres',
        'psql', '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-U', $superuser, '-d', $Database
    )
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = $Sql | & $docker @commandArguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw ("Database provisioning failed with exit code {0}.{1}{2}" -f $exitCode, [Environment]::NewLine, ($output -join [Environment]::NewLine))
    }
    if ($Capture) {
        return [pscustomobject]@{
            ExitCode = $exitCode
            Output   = ($output -join [Environment]::NewLine)
        }
    }
}

function Invoke-BootstrapQuery {
    param(
        [Parameter(Mandatory = $true)][string]$Sql,
        [string]$Database = 'postgres'
    )
    $docker = Resolve-DockerCli
    $values = Read-DbEnv
    $superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    $composeFile = Join-Path (Get-RepoRoot) 'infra\compose.yaml'
    $envFile = Get-DbEnvPath
    $commandArguments = @(
        'compose', '--env-file', $envFile, '-f', $composeFile,
        'exec', '-T', 'postgres',
        'psql', '-X', '-q', '-tA', '-v', 'ON_ERROR_STOP=1', '-U', $superuser, '-d', $Database, '-c', $Sql
    )
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $docker @commandArguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($exitCode -ne 0) {
        throw ("Query failed with exit code {0}: {1}" -f $exitCode, ($output -join [Environment]::NewLine))
    }
    return (($output -join "`n").Trim())
}

function Invoke-TcpPsql {
    param(
        [Parameter(Mandatory = $true)][string]$User,
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][string]$Database,
        [Parameter(Mandatory = $true)][string]$Sql,
        [int]$Port = 0
    )
    $values = Read-DbEnv
    if ($Port -eq 0) {
        $Port = [int](Get-EnvValue $values 'VERSORA_DB_PORT')
    }
    $psql = Resolve-PsqlCli

    if ($null -ne $psql) {
        $previous = $env:PGPASSWORD
        $previousPreference = $ErrorActionPreference
        $env:PGPASSWORD = $Password
        $ErrorActionPreference = 'Continue'
        try {
            $output = & $psql -X -q -tA -v ON_ERROR_STOP=1 -h 127.0.0.1 -p $Port -U $User -d $Database -c $Sql 2>&1
            $exitCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousPreference
            if ($null -eq $previous) {
                Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
            }
            else {
                $env:PGPASSWORD = $previous
            }
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            Output   = ($output -join [Environment]::NewLine)
            Via      = 'host-psql'
        }
    }

    # Fallback for machines without a host psql client. The password is
    # passed to the container process environment, never stored.
    $docker = Resolve-DockerCli
    $composeFile = Join-Path (Get-RepoRoot) 'infra\compose.yaml'
    $envFile = Get-DbEnvPath
    $commandArguments = @(
        'compose', '--env-file', $envFile, '-f', $composeFile,
        'exec', '-T', '-e', "PGPASSWORD=$Password", 'postgres',
        'psql', '-X', '-q', '-tA', '-v', 'ON_ERROR_STOP=1',
        '-h', '127.0.0.1', '-p', '5432', '-U', $User, '-d', $Database, '-c', $Sql
    )
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $docker @commandArguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = ($output -join [Environment]::NewLine)
        Via      = 'container-psql'
    }
}

function Wait-ContainerHealthy {
    param([int]$TimeoutSeconds = 120)
    $docker = Resolve-DockerCli
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $containerId = (Invoke-Compose -Arguments @('ps', '-q', 'postgres') -Capture).Output.Trim()
        if (-not [string]::IsNullOrWhiteSpace($containerId)) {
            $previousPreference = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $health = & $docker inspect --format '{{.State.Health.Status}}' $containerId 2>$null
                $inspectExitCode = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $previousPreference
            }
            if ($inspectExitCode -eq 0 -and $health -eq 'healthy') {
                return $containerId
            }
            if ($inspectExitCode -eq 0 -and $health -eq 'unhealthy') {
                throw 'PostgreSQL container reports unhealthy.'
            }
        }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)
    throw "PostgreSQL did not become healthy within $TimeoutSeconds seconds."
}

function Assert-TestDatabaseName {
    param([string]$Database)
    if ($Database -notmatch '^versora_(main|codex|opencode|mistral)_test$') {
        throw "Refusing destructive operation on '$Database'; only per-worktree _test databases are allowed."
    }
}

function Get-BackupDirectory {
    $values = Read-DbEnv
    $directory = Get-EnvValue $values 'VERSORA_DB_BACKUP_DIR'
    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    return $directory
}

function Write-PgAdminConfig {
    $values = Read-DbEnv
    $directory = Get-EnvValue $values 'VERSORA_PGADMIN_DIR'
    $superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    $superuserPassword = Get-EnvValue $values 'POSTGRES_SUPERUSER_PASSWORD'
    Assert-UrlSafeSecret $superuserPassword 'POSTGRES_SUPERUSER_PASSWORD'

    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $servers = @{
        Servers = @{
            '1' = @{
                Name                 = 'Versora (Docker)'
                Group                = 'Versora'
                Host                 = 'postgres'
                Port                 = 5432
                MaintenanceDB        = 'postgres'
                Username             = $superuser
                Comment              = 'Local Compose cluster. Use the published loopback port from the host.'
                ConnectionParameters = @{
                    sslmode        = 'prefer'
                    connect_timeout = 10
                }
            }
        }
    }

    $json = ($servers | ConvertTo-Json -Depth 8) + "`n"
    [System.IO.File]::WriteAllText(
        (Join-Path $directory 'servers.json'),
        $json,
        (New-Object System.Text.UTF8Encoding($false))
    )

    # pgAdmin does not import password fields from servers.json. The
    # container entrypoint copies PGPASS_FILE into the user's storage
    # directory, where libpq can read it. URL-safe passwords contain no
    # colon, so the colon-delimited format is unambiguous.
    $pgpass = ('postgres:5432:*:{0}:{1}' -f $superuser, $superuserPassword) + "`n"
    [System.IO.File]::WriteAllText(
        (Join-Path $directory 'pgpass'),
        $pgpass,
        (New-Object System.Text.UTF8Encoding($false))
    )
}

function New-DatabaseBackup {
    param(
        [Parameter(Mandatory = $true)][string]$Database,
        [string]$OutDirectory = (Get-BackupDirectory)
    )
    if ($Database -notmatch '^versora_(main|codex|opencode|mistral)(_test)?$') {
        throw "Unknown Versora database '$Database'."
    }
    if (-not (Test-Path -LiteralPath $OutDirectory)) {
        New-Item -ItemType Directory -Path $OutDirectory -Force | Out-Null
    }
    $values = Read-DbEnv
    $superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    $fileName = '{0}-{1}.dump' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $Database
    $containerPath = '/backups/' + $fileName

    Invoke-Compose -Arguments @('exec', '-T', 'postgres', 'pg_dump', '-U', $superuser, '-Fc', '-d', $Database, '-f', $containerPath)
    Invoke-Compose -Arguments @('exec', '-T', 'postgres', 'pg_restore', '-l', $containerPath) -Capture | Out-Null

    $hostPath = Join-Path $OutDirectory $fileName
    if (-not (Test-Path -LiteralPath $hostPath)) {
        throw "Backup completed inside the container but was not visible on the host at $hostPath."
    }
    return [pscustomobject]@{
        Database      = $Database
        FileName      = $fileName
        HostPath      = $hostPath
        ContainerPath = $containerPath
        SizeBytes     = (Get-Item -LiteralPath $hostPath).Length
    }
}

function Restore-DatabaseBackup {
    param(
        [Parameter(Mandatory = $true)][string]$Database,
        [Parameter(Mandatory = $true)][string]$FileName,
        [switch]$Force
    )
    if (-not $Force) {
        Assert-TestDatabaseName $Database
    }
    if ($FileName -notmatch '^[A-Za-z0-9._-]+\.dump$') {
        throw "Invalid backup file name '$FileName'."
    }
    $values = Read-DbEnv
    $superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
    $containerPath = '/backups/' + $FileName

    Invoke-Compose -Arguments @('exec', '-T', 'postgres', 'test', '-f', $containerPath) -Capture | Out-Null
    Invoke-Compose -Arguments @(
        'exec', '-T', 'postgres',
        'pg_restore', '-U', $superuser, '-d', $Database,
        '--clean', '--if-exists', '--exit-on-error', $containerPath
    )
}

function Set-EnvFileValues {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][System.Collections.Specialized.OrderedDictionary]$Values
    )
    $lines = @()
    if (Test-Path -LiteralPath $Path) {
        $lines = @(Get-Content -LiteralPath $Path)
    }
    $seen = @{}
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        $matched = $false
        if ($line -match '^(?<key>[A-Za-z_][A-Za-z0-9_]*)=(?<value>.*)$') {
            $key = $Matches['key']
            if ($Values.Contains($key)) {
                $result.Add(($key + '=' + $Values[$key]))
                $seen[$key] = $true
                $matched = $true
            }
        }
        if (-not $matched) {
            $result.Add($line)
        }
    }
    foreach ($key in $Values.Keys) {
        if (-not $seen.ContainsKey($key)) {
            $result.Add(($key + '=' + $Values[$key]))
        }
    }
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, (($result -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
}

function New-UrlSafeSecret {
    param([int]$ByteCount = 32)
    $buffer = New-Object byte[] $ByteCount
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($buffer)
    }
    finally {
        $generator.Dispose()
    }
    return ([Convert]::ToBase64String($buffer).TrimEnd('=').Replace('+', '-').Replace('/', '_'))
}
