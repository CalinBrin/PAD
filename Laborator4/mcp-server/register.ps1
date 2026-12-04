# Registers server.py in Claude Desktop with the current gateway address
# (the edge address changes at every power.ps1 on), like register.sh.
# Usage: powershell -ExecutionPolicy Bypass -File mcp-server\register.ps1 [url]
# Then quit Claude Desktop completely (tray icon -> Quit) and open it again.
param([string]$Url = '')
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
if (-not $Url) {
    $region = if ($env:AWS_REGION) { $env:AWS_REGION } else { 'eu-north-1' }
    $dns = "$(& aws ec2 describe-instances --region $region --filters 'Name=tag:Project,Values=pad-lab4' 'Name=tag:Node,Values=edge' `
        'Name=instance-state-name,Values=running' --query 'Reservations[].Instances[].PublicDnsName' --output text)".Trim()
    if (-not $dns) { Write-Host 'edge is not running: scripts\power.ps1 on' -ForegroundColor Red; exit 1 }
    $Url = "http://$dns"
}
try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "$Url/employees?limit=1" | Out-Null }
catch { Write-Host "the gateway at $Url does not answer" -ForegroundColor Red; exit 1 }
& uv run mcp install server.py -v "GATEWAY_URL=$Url"
Write-Host "registered with GATEWAY_URL=$Url; quit Claude Desktop completely and open it again" -ForegroundColor Green
