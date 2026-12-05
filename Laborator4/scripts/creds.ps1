# Fetches what a client needs to call the API in AWS, like creds.sh: from the
# edge instance (pad-secrets) into Laborator4\.pad\ (ignored by Git):
#   .pad\ca.crt  the private certificate authority of the HTTPS certificate
#   .pad\token   the bearer token (Authorization: Bearer <token>)
# Over SSH through EC2 Instance Connect: only an AWS identity with the rights
# gets them.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\creds.ps1
#   curl.exe --ssl-no-revoke --cacert .pad\ca.crt -H "Authorization: Bearer $(Get-Content .pad\token)" https://<edge>/employees/emp-j-001
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'ssh-lib.ps1')
$dir = Join-Path (Split-Path -Parent $PSScriptRoot) '.pad'
try { Fetch-Creds $dir } finally { Remove-SshKey }
Write-Host "credentials in ${dir}: ca.crt, token"
