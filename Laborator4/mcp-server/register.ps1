# Registers server.py in Claude Desktop with the current gateway address
# (HTTPS), the API token and the CA certificate, like register.sh. The edge
# address changes at every power.ps1 on: run this after it.
# Usage: powershell -ExecutionPolicy Bypass -File mcp-server\register.ps1 [url]
# Then quit Claude Desktop completely (tray icon -> Quit) and open it again.
# Token and CA: ..\.pad\ (..\scripts\creds.ps1 fetches them over SSH).
param([string]$Url = '')
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$Pad = Join-Path (Split-Path -Parent $PSScriptRoot) '.pad'
if (-not $Url) {
    $region = if ($env:AWS_REGION) { $env:AWS_REGION } else { 'eu-north-1' }
    $dns = "$(& aws ec2 describe-instances --region $region --filters 'Name=tag:Project,Values=pad-lab4' 'Name=tag:Node,Values=edge' `
        'Name=instance-state-name,Values=running' --query 'Reservations[].Instances[].PublicDnsName' --output text)".Trim()
    if (-not $dns) { Write-Host 'edge is not running: scripts\power.ps1 on' -ForegroundColor Red; exit 1 }
    $Url = "https://$dns"
}
if (-not (Test-Path (Join-Path $Pad 'token'))) {
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\creds.ps1')
}
$token = (Get-Content -Raw (Join-Path $Pad 'token')).Trim()
$ca = Join-Path $Pad 'ca.crt'
$curl = 'curl'
$a = @('-sf', '-o', '/dev/null', '--max-time', '10', '--cacert', $ca, '-H', "Authorization: Bearer $token")
if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $curl = 'curl.exe'; $a = @('-sf', '-o', 'NUL', '--max-time', '10', '--ssl-no-revoke', '--cacert', $ca, '-H', "Authorization: Bearer $token") }
& $curl @a "$Url/employees?limit=1"
if ($LASTEXITCODE -ne 0) { Write-Host "the gateway at $Url does not answer with this token (try scripts\creds.ps1)" -ForegroundColor Red; exit 1 }
# the token goes to the local configuration of Claude Desktop only, never into Git
& uv run mcp install server.py -v "GATEWAY_URL=$Url" -v "API_TOKEN=$token" -v "GATEWAY_CA=$ca" | Out-Null
Write-Host "registered with GATEWAY_URL=$Url (token and CA from $Pad); quit Claude Desktop completely and open it again" -ForegroundColor Green
