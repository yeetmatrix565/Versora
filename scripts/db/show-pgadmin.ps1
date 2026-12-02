[CmdletBinding()]
param()

. "$PSScriptRoot\_common.ps1"

$values = Read-DbEnv
$port = Get-EnvValue $values 'VERSORA_PGADMIN_PORT'
$email = Get-EnvValue $values 'PGADMIN_DEFAULT_EMAIL'
$password = Get-EnvValue $values 'PGADMIN_DEFAULT_PASSWORD'

Write-Warning 'This output contains the pgAdmin login password. Do not commit it or paste it into chat.'
Write-Output ("URL=http://127.0.0.1:{0}/" -f $port)
Write-Output ('Email=' + $email)
Write-Output ('Password=' + $password)
