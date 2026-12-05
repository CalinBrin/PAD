# A whole virtual machine of the system stops while a client keeps sending
# requests, like demo-cloud.sh: the EC2 instance dw-b (replica dw-3) is
# stopped through the AWS API, then started again. Expected: no failed
# request, dw-1 and dw-2 serve alone, dw-3 comes back by itself.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\demo-cloud.ps1 [-Log <file>]
param([string]$Log = '')
. (Join-Path $PSScriptRoot 'lib.ps1')
if (-not $env:AWS_REGION) { $env:AWS_REGION = 'eu-north-1' }
$env:AWS_PAGER = ''
$Project = 'pad-lab4'
if ($Log -eq '') { $Log = Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/evidence/cloud-instance-down.log' }
New-Item -ItemType Directory -Force (Split-Path -Parent $Log) | Out-Null
Set-Content -Path $Log -Value $null

function Describe([string]$Node, [string]$Field) {
    "$(& aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" "Name=tag:Node,Values=$Node" `
        'Name=instance-state-name,Values=pending,running,stopping,stopped' --query "Reservations[].Instances[].$Field" --output text)".Trim()
}
$P = 'https://' + (Describe 'edge' 'PublicDnsName')
# the API needs the token and trusts the private CA (.pad\, scripts\creds.ps1)
if (-not (Test-Path '.pad/token')) { & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'creds.ps1') | Out-Null }
Use-ApiCreds
$dwb = Describe 'dw-b' 'InstanceId'
function Now { (Get-Date).ToUniversalTime().ToString('HH:mm:ss') }
function Say([string]$Text) { $l = (Now) + '  ' + $Text; Write-Host $l; Add-Content -Path $Log -Value $l }

$script:lines = New-Object System.Collections.ArrayList
function Traffic([int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        $r = Http GET ("$P/employees/emp-j-00" + (Get-Random -Minimum 1 -Maximum 10)) '' @{ 'Cache-Control' = 'no-cache'; 'X-Correlation-ID' = 'demo-instance-down' }
        $att = Hdr $r 'x-attempts'; if (-not $att) { $att = '1' }
        $l = '{0}  GET -> HTTP {1} upstream={2} attempts={3}' -f (Now), $r.Status, (Hdr $r 'x-upstream'), $att
        Add-Content -Path $Log -Value $l
        [void]$script:lines.Add($l)
        Start-Sleep -Milliseconds 500
    }
}
function Summary {
    $script:lines | ForEach-Object { ($_ -split '\s+')[3..5] -join ' ' } | Group-Object | Sort-Object Name |
        ForEach-Object { $s = '     {0,4} {1}' -f $_.Count, $_.Name; Write-Host $s; Add-Content -Path $Log -Value $s }
    $script:lines.Clear()
}

Say "== demo: the EC2 instance dw-b (replica dw-3) stops under traffic; proxy $P"
Say '1. before: 20 s of traffic'
Traffic 20; Summary
Say "2. aws ec2 stop-instances dw-b ($dwb), traffic continues"
Say ('dw-b: ' + (& aws ec2 stop-instances --instance-ids $dwb --query 'StoppingInstances[0].CurrentState.Name' --output text))
Traffic 60; Summary
Say ('   dw-b state: ' + (Describe 'dw-b' 'State.Name'))
Say '3. aws ec2 start-instances dw-b, traffic continues until dw-3 answers again'
& aws ec2 wait instance-stopped --instance-ids $dwb
Say ('dw-b: ' + (& aws ec2 start-instances --instance-ids $dwb --query 'StartingInstances[0].CurrentState.Name' --output text))
for ($i = 0; $i -lt 24; $i++) {
    Traffic 10
    if ($script:lines | Where-Object { $_ -match 'upstream=dw-3' }) { break }
}
Summary

$all = Get-Content $Log | Where-Object { $_ -match ' GET -> ' }
$failed = @($all | Where-Object { $_ -notmatch 'HTTP 200' }).Count
Say ('== result: {0} requests, {1} not answered with 200' -f @($all).Count, $failed)
if ($failed -ne 0) { exit 1 }
