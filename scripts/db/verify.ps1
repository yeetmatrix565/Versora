[CmdletBinding()]
param(
    [switch]$SkipPersistence,
    [switch]$SkipBackupRestore
)

. "$PSScriptRoot\_common.ps1"

$results = New-Object System.Collections.Generic.List[object]

function Add-Check {
    param(
        [string]$Name,
        [bool]$Ok,
        [string]$Detail = ''
    )
    $null = $results.Add([pscustomobject]@{
        Name   = $Name
        Ok     = $Ok
        Detail = $Detail
    })
    $prefix = if ($Ok) { '[PASS]' } else { '[FAIL]' }
    $color = if ($Ok) { 'Green' } else { 'Red' }
    $line = $prefix + ' ' + $Name
    if (-not [string]::IsNullOrWhiteSpace($Detail)) {
        $line += ' - ' + $Detail
    }
    Write-Host $line -ForegroundColor $color
}

function Add-CheckFromException {
    param(
        [string]$Name,
        [scriptblock]$Action
    )
    try {
        & $Action
        Add-Check $Name $true
    }
    catch {
        Add-Check $Name $false $_.Exception.Message
    }
}

$values = Read-DbEnv
$port = [int](Get-EnvValue $values 'VERSORA_DB_PORT')
$volume = Get-EnvValue $values 'VERSORA_DB_VOLUME'
$pgadminPort = [int](Get-EnvValue $values 'VERSORA_PGADMIN_PORT')
$pgadminEmail = Get-EnvValue $values 'PGADMIN_DEFAULT_EMAIL'
$pgadminDirectory = Get-EnvValue $values 'VERSORA_PGADMIN_DIR'
$pgadminVolume = Get-EnvValue $values 'VERSORA_PGADMIN_VOLUME'
$superuser = Get-EnvValue $values 'POSTGRES_SUPERUSER'
$worktrees = Get-WorktreeNames

Assert-DockerEngine
$containerId = (Invoke-Compose -Arguments @('ps', '-q', 'postgres') -Capture).Output.Trim()
if ([string]::IsNullOrWhiteSpace($containerId)) {
    throw 'PostgreSQL is not running. Run scripts\db\up.ps1 first.'
}
$containerId = Wait-ContainerHealthy
$docker = Resolve-DockerCli

Write-Host '== Cluster =='
$health = (& $docker inspect --format '{{.State.Health.Status}}' $containerId).Trim()
Add-Check 'container health' ($health -eq 'healthy') $health

$pgadminId = (Invoke-Compose -Arguments @('ps', '-q', 'pgadmin') -Capture).Output.Trim()
if ([string]::IsNullOrWhiteSpace($pgadminId)) {
    throw 'pgAdmin container is not running. Run scripts\db\up.ps1 first.'
}
$pgadminHealth = (& $docker inspect --format '{{.State.Health.Status}}' $pgadminId).Trim()
Add-Check 'pgAdmin container health' ($pgadminHealth -eq 'healthy') $pgadminHealth

$server = Invoke-BootstrapQuery "SELECT current_setting('server_version') || '|' || current_setting('server_encoding')"
$serverParts = $server -split '\|'
Add-Check 'PostgreSQL 18 line' ($serverParts[0] -match '^18\.') $serverParts[0]
Add-Check 'UTF8 server encoding' ($serverParts[1] -eq 'UTF8') $serverParts[1]

$hba = Invoke-BootstrapQuery "SELECT string_agg(DISTINCT auth_method, ',') FROM pg_hba_file_rules WHERE type = 'host'"
Add-Check 'host authentication is SCRAM' ($hba -eq 'scram-sha-256') $hba

$passwordEncryption = Invoke-BootstrapQuery 'SHOW password_encryption'
Add-Check 'password_encryption is SCRAM' ($passwordEncryption -eq 'scram-sha-256') $passwordEncryption

Write-Host ''
Write-Host '== pgAdmin =='
Add-CheckFromException 'pgAdmin HTTP ping' {
    $response = Invoke-WebRequest ("http://127.0.0.1:{0}/misc/ping" -f $pgadminPort) -UseBasicParsing -TimeoutSec 5
    if ($response.StatusCode -ne 200 -or $response.Content -notmatch 'PING') {
        throw ("status {0}, body {1}" -f $response.StatusCode, $response.Content)
    }
}

Add-CheckFromException 'pgAdmin preloaded server definition' {
    $serversFile = Join-Path $pgadminDirectory 'servers.json'
    if (-not (Test-Path -LiteralPath $serversFile)) {
        throw "missing $serversFile"
    }
    $definition = Get-Content -LiteralPath $serversFile -Raw | ConvertFrom-Json
    $entry = $definition.Servers.'1'
    if ($null -eq $entry) {
        throw 'server entry 1 is missing'
    }
    if ($entry.Host -ne 'postgres' -or [int]$entry.Port -ne 5432 -or $entry.Username -ne $superuser) {
        throw ("unexpected entry {0}:{1} as {2}" -f $entry.Host, $entry.Port, $entry.Username)
    }
}

$pgpassFile = Join-Path $pgadminDirectory 'pgpass'
$pgpassExists = (Test-Path -LiteralPath $pgpassFile) -and ((Get-Item -LiteralPath $pgpassFile).Length -gt 0)
Add-Check 'pgAdmin pgpass file exists' $pgpassExists $pgpassFile

$pgadminUserDirectory = $pgadminEmail.Replace('@', '_')
$pgAdminConnection = Invoke-Compose -Arguments @(
    'exec', '-T', '-e', "PGPASSFILE=/var/lib/pgadmin/storage/$pgadminUserDirectory/.pgpass",
    'pgadmin', '/usr/local/pgsql-18/psql',
    '-h', 'postgres', '-U', $superuser, '-d', 'postgres', '-tAc', 'SELECT 1'
) -Capture -AllowFailure
Add-Check 'pgAdmin reaches PostgreSQL using pgpass' ($pgAdminConnection.ExitCode -eq 0 -and $pgAdminConnection.Output.Trim() -eq '1') $pgAdminConnection.Output.Trim()

Write-Host ''
Write-Host '== Databases and extensions =='
$databases = @()
foreach ($worktree in $worktrees) {
    $databases += Get-WorktreeDatabase -Worktree $worktree
    $databases += Get-WorktreeDatabase -Worktree $worktree -Test
}
foreach ($database in $databases) {
    $extension = Invoke-BootstrapQuery -Database $database -Sql "SELECT COALESCE((SELECT extversion FROM pg_extension WHERE extname = 'vector'), 'missing')"
    Add-Check "pgvector in $database" ($extension -eq '0.8.7') $extension
}

$distanceText = Invoke-BootstrapQuery -Database 'versora_main' -Sql "SELECT ('[1,2,3]'::vector <-> '[4,5,6]'::vector)::text"
$distance = [double]::Parse($distanceText, [System.Globalization.CultureInfo]::InvariantCulture)
Add-Check 'pgvector L2 distance' ([math]::Abs($distance - [math]::Sqrt(27)) -lt 1e-9) $distanceText

Write-Host ''
Write-Host '== Roles =='
foreach ($worktree in $worktrees) {
    $role = Get-WorktreeRole $worktree
    $attributes = Invoke-BootstrapQuery -Sql "SELECT rolsuper || '|' || rolcreatedb || '|' || rolcreaterole || '|' || rolcanlogin FROM pg_roles WHERE rolname = '$role'"
    Add-Check "least privilege for $role" ($attributes -eq 'false|false|false|true') $attributes
}

Write-Host ''
Write-Host '== Isolation =='
$psqlClient = Resolve-PsqlCli
if ($null -eq $psqlClient) {
    Write-Warning 'No host psql found; using the container client for TCP checks.'
}

foreach ($worktree in $worktrees) {
    $role = Get-WorktreeRole $worktree
    $password = Get-WorktreePassword -Values $values -Worktree $worktree
    $ownDatabase = Get-WorktreeDatabase -Worktree $worktree
    $expected = $role + '|' + $ownDatabase

    $own = Invoke-TcpPsql -User $role -Password $password -Database $ownDatabase -Sql "SELECT current_user || '|' || current_database()" -Port $port
    Add-Check "connect $role to $ownDatabase" ($own.ExitCode -eq 0 -and $own.Output.Trim() -eq $expected) $own.Output.Trim()

    $testDatabase = Get-WorktreeDatabase -Worktree $worktree -Test
    $expectedTest = $role + '|' + $testDatabase
    $test = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "SELECT current_user || '|' || current_database()" -Port $port
    Add-Check "connect $role to $testDatabase" ($test.ExitCode -eq 0 -and $test.Output.Trim() -eq $expectedTest) $test.Output.Trim()

    $peerFailures = @()
    foreach ($other in $worktrees) {
        if ($other -eq $worktree) {
            continue
        }
        foreach ($peerIsTest in @($false, $true)) {
            $peerDatabase = Get-WorktreeDatabase -Worktree $other -Test:$peerIsTest
            $denied = Invoke-TcpPsql -User $role -Password $password -Database $peerDatabase -Sql 'SELECT 1' -Port $port
            $ok = $denied.ExitCode -ne 0 -and $denied.Output -match 'permission denied'
            if (-not $ok) {
                $peerFailures += ($peerDatabase + ': ' + $denied.Output.Trim())
            }
        }
    }
    Add-Check "deny $role to all peer databases" ($peerFailures.Count -eq 0) ($peerFailures -join ' | ')
}

$escalationRole = 'verify_escalation_' + (Get-Date -Format 'yyyyMMddHHmmss')
$escalation = Invoke-TcpPsql -User 'versora_opencode' -Password (Get-WorktreePassword -Values $values -Worktree 'opencode') -Database 'versora_opencode' -Sql "CREATE ROLE $escalationRole" -Port $port
$escalationOk = $escalation.ExitCode -ne 0 -and $escalation.Output -match 'permission denied'
Add-Check 'app role cannot create roles' $escalationOk $escalation.Output.Trim()
Invoke-BootstrapSql -Sql "DROP ROLE IF EXISTS $escalationRole;" -AllowFailure

$maintenance = Invoke-TcpPsql -User 'versora_opencode' -Password (Get-WorktreePassword -Values $values -Worktree 'opencode') -Database 'postgres' -Sql 'SELECT 1' -Port $port
$maintenanceOk = $maintenance.ExitCode -ne 0 -and $maintenance.Output -match 'permission denied'
Add-Check 'app role cannot open maintenance database' $maintenanceOk $maintenance.Output.Trim()

Write-Host ''
Write-Host '== Network and storage =='
$listeners = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
$addresses = @($listeners | Select-Object -ExpandProperty LocalAddress -Unique)
$nonLoopback = @($addresses | Where-Object { $_ -notin @('127.0.0.1', '::1') })
Add-Check 'port bound to loopback only' ($listeners.Count -gt 0 -and $nonLoopback.Count -eq 0) ($addresses -join ', ')

$pgadminListeners = @(Get-NetTCPConnection -LocalPort $pgadminPort -State Listen -ErrorAction SilentlyContinue)
$pgadminAddresses = @($pgadminListeners | Select-Object -ExpandProperty LocalAddress -Unique)
$pgadminNonLoopback = @($pgadminAddresses | Where-Object { $_ -notin @('127.0.0.1', '::1') })
Add-Check 'pgAdmin port bound to loopback only' ($pgadminListeners.Count -gt 0 -and $pgadminNonLoopback.Count -eq 0) ($pgadminAddresses -join ', ')

& $docker volume inspect --format '{{.Name}}' $volume *> $null
Add-Check "volume $volume exists" ($LASTEXITCODE -eq 0)

& $docker volume inspect --format '{{.Name}}' $pgadminVolume *> $null
Add-Check "volume $pgadminVolume exists" ($LASTEXITCODE -eq 0)

if (-not $SkipPersistence) {
    Write-Host ''
    Write-Host '== Persistence =='
    $testDatabase = Get-WorktreeDatabase -Worktree 'opencode' -Test
    $role = Get-WorktreeRole 'opencode'
    $password = Get-WorktreePassword -Values $values -Worktree 'opencode'
    $table = 'verify_persistence_' + (Get-Date -Format 'yyyyMMddHHmmss')

    Add-CheckFromException 'create persistence sentinel' {
        $create = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "CREATE TABLE $table (id integer PRIMARY KEY, v vector(3)); INSERT INTO $table VALUES (1, '[1,2,3]');" -Port $port
        if ($create.ExitCode -ne 0) { throw $create.Output.Trim() }
    }

    Add-CheckFromException 'restart container' {
        Invoke-Compose -Arguments @('restart', 'postgres')
        $null = Wait-ContainerHealthy
    }
    $afterRestart = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "SELECT count(*) FROM $table" -Port $port
    Add-Check 'data survives restart' ($afterRestart.ExitCode -eq 0 -and $afterRestart.Output.Trim() -eq '1') $afterRestart.Output.Trim()

    Add-CheckFromException 'recreate container' {
        Invoke-Compose -Arguments @('down')
        Invoke-Compose -Arguments @('up', '-d', '--wait', '--wait-timeout', '180')
        $null = Wait-ContainerHealthy
    }
    $afterRecreate = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "SELECT count(*) FROM $table" -Port $port
    Add-Check 'data survives container recreation' ($afterRecreate.ExitCode -eq 0 -and $afterRecreate.Output.Trim() -eq '1') $afterRecreate.Output.Trim()

    $drop = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "DROP TABLE IF EXISTS $table" -Port $port
    Add-Check 'drop persistence sentinel' ($drop.ExitCode -eq 0) $drop.Output.Trim()
}

if (-not $SkipBackupRestore) {
    Write-Host ''
    Write-Host '== Backup and restore =='
    $testDatabase = Get-WorktreeDatabase -Worktree 'opencode' -Test
    $role = Get-WorktreeRole 'opencode'
    $password = Get-WorktreePassword -Values $values -Worktree 'opencode'
    $table = 'verify_restore_' + (Get-Date -Format 'yyyyMMddHHmmss')

    Add-CheckFromException 'create restore sentinel' {
        $create = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "CREATE TABLE $table (id integer PRIMARY KEY, v vector(3)); INSERT INTO $table VALUES (1, '[1,2,3]');" -Port $port
        if ($create.ExitCode -ne 0) { throw $create.Output.Trim() }
    }

    $backup = $null
    Add-CheckFromException 'create backup' {
        $script:backup = New-DatabaseBackup -Database $testDatabase
        if (-not (Test-Path -LiteralPath $script:backup.HostPath)) { throw 'backup file missing on host' }
    }
    if ($null -ne $backup) {
        Add-Check 'backup archive is readable' ($backup.SizeBytes -gt 0) ("{0:N0} KB" -f ($backup.SizeBytes / 1KB))
    }

    $drop = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "DROP TABLE $table" -Port $port
    Add-Check 'drop restore sentinel' ($drop.ExitCode -eq 0) $drop.Output.Trim()

    if ($null -ne $backup) {
        Add-CheckFromException 'restore backup' {
            Restore-DatabaseBackup -Database $testDatabase -FileName $backup.FileName
        }
        $restored = Invoke-TcpPsql -User $role -Password $password -Database $testDatabase -Sql "SELECT (SELECT count(*) FROM $table) || '|' || (SELECT v::text FROM $table WHERE id = 1)" -Port $port
        Add-Check 'restore returns row and vector' ($restored.ExitCode -eq 0 -and $restored.Output.Trim() -eq '1|[1,2,3]') $restored.Output.Trim()
    }
}

Write-Host ''
Write-Host '== Test database reset =='
Add-CheckFromException 'reset opencode test database' {
    & (Join-Path $PSScriptRoot 'reset-test-db.ps1') -Worktree opencode
}
$remaining = Invoke-BootstrapQuery -Database (Get-WorktreeDatabase -Worktree 'opencode' -Test) -Sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name LIKE 'verify_%'"
Add-Check 'test database is empty after reset' ($remaining -eq '0') $remaining

Write-Host ''
Write-Host '== Secret hygiene =='
Push-Location (Get-RepoRoot)
try {
    & git check-ignore -q .env *> $null
    Add-Check '.env is gitignored' ($LASTEXITCODE -eq 0)

    $trackedEnv = @(& git ls-files | Where-Object { $_ -match '(^|/)\.env$' })
    Add-Check 'no tracked .env file' ($trackedEnv.Count -eq 0) ($trackedEnv -join ', ')

    $trackedBackups = @(& git ls-files | Where-Object { $_ -match '(^|/)backups/' })
    Add-Check 'no tracked backup files' ($trackedBackups.Count -eq 0) ($trackedBackups -join ', ')

    $status = @(& git status --porcelain)
    $badStatus = @($status | Where-Object { $_ -match '(^|\s)\.env$' -or $_ -match '^\?\? backups/' })
    Add-Check 'no secrets or repo-local backups in git status' ($badStatus.Count -eq 0) ($badStatus -join '; ')

    $backupDirectory = Get-EnvValue $values 'VERSORA_DB_BACKUP_DIR'
    $repoRoot = [System.IO.Path]::GetFullPath((Get-RepoRoot))
    $backupInsideRepo = [System.IO.Path]::GetFullPath($backupDirectory).StartsWith(
        $repoRoot,
        [System.StringComparison]::OrdinalIgnoreCase
    )
    Add-Check 'backup directory is outside the repository' (-not $backupInsideRepo) $backupDirectory
    $pgadminInsideRepo = [System.IO.Path]::GetFullPath($pgadminDirectory).StartsWith(
        $repoRoot,
        [System.StringComparison]::OrdinalIgnoreCase
    )
    Add-Check 'pgAdmin directory is outside the repository' (-not $pgadminInsideRepo) $pgadminDirectory

    $secrets = @(
        (Get-EnvValue $values 'POSTGRES_SUPERUSER_PASSWORD'),
        (Get-WorktreePassword -Values $values -Worktree 'opencode'),
        (Get-EnvValue $values 'PGADMIN_DEFAULT_PASSWORD')
    )
    $leakedFiles = @()
    foreach ($trackedFile in @(& git ls-files)) {
        foreach ($secret in $secrets) {
            if (Select-String -Path $trackedFile -SimpleMatch -Pattern $secret -Quiet -ErrorAction SilentlyContinue) {
                $leakedFiles += $trackedFile
                break
            }
        }
    }
    Add-Check 'generated passwords absent from tracked files' ($leakedFiles.Count -eq 0) (($leakedFiles | Select-Object -Unique) -join ', ')
}
finally {
    Pop-Location
}

Write-Host ''
$failed = @($results | Where-Object { -not $_.Ok })
Write-Host ("{0} checks, {1} failed." -f $results.Count, $failed.Count)
if ($failed.Count -gt 0) {
    exit 1
}
