# Builds the current commit and installs it in AWS, like deploy.sh:
#   build -> upload to S3 -> pad-deploy on dw-a, dw-b, edge (Systems Manager,
#   one node at a time, stop at the first failure) -> releases/current ->
#   smoke test of the public URL.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1 [-Release <name>]
# Needs Go, the AWS CLI (aws configure) and `terraform apply` done once.
param([string]$Release = '')
# 'Continue': in Windows PowerShell 5.1 'Stop' turns the stderr of native
# commands into errors; failures are detected with $LASTEXITCODE instead
$ErrorActionPreference = 'Continue'
$Lab = Split-Path -Parent $PSScriptRoot
if (-not $env:AWS_REGION) { $env:AWS_REGION = 'eu-central-1' }
$env:AWS_PAGER = ''
$Project = 'pad-lab4'
if ($env:PROJECT) { $Project = $env:PROJECT }

# the PowerShell running this script (powershell.exe on Windows, pwsh elsewhere)
$PS = (Get-Process -Id $PID).Path

function Aws {
    $out = & aws @args
    if ($LASTEXITCODE -ne 0) { throw "aws $($args -join ' ') failed" }
    return $out
}

$art = (& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build.ps1') -Release $Release | Select-Object -Last 1)
if ($LASTEXITCODE -ne 0) { throw 'build failed' }
$rel = Split-Path -Leaf (Split-Path -Parent $art)

$account = (Aws sts get-caller-identity --query Account --output text).Trim()
$bucket = "$Project-artifacts-$account"
Write-Host "release $rel -> s3://$bucket/releases/$rel/"
Aws s3 cp --only-show-errors $art "s3://$bucket/releases/$rel/" | Out-Null
Aws s3 cp --only-show-errors "$art.sha256" "s3://$bucket/releases/$rel/" | Out-Null

function Instance([string]$Node) {
    (Aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" "Name=tag:Node,Values=$Node" `
        "Name=instance-state-name,Values=running" --query 'Reservations[].Instances[].InstanceId' --output text).Trim()
}

# the command goes through a JSON file: Windows PowerShell 5.1 strips the
# double quotes of JSON passed as a native argument
$params = [System.IO.Path]::GetTempFileName()
[System.IO.File]::WriteAllText($params, ('{"commands":["pad-deploy ' + $rel + '"]}'), (New-Object System.Text.UTF8Encoding($false)))
$paramsUri = 'file://' + ($params -replace '\\', '/')

foreach ($node in @('dw-a', 'dw-b', 'edge')) {
    $id = Instance $node
    if (-not $id) { throw "no running instance for ${node}: terraform apply first" }
    Write-Host "== $node ($id)"
    $cmd = (Aws ssm send-command --instance-ids $id --document-name AWS-RunShellScript `
        --comment "pad-lab4 deploy $rel" --timeout-seconds 600 --parameters $paramsUri `
        --query Command.CommandId --output text).Trim()
    do {
        Start-Sleep -Seconds 3
        $status = (& aws ssm get-command-invocation --command-id $cmd --instance-id $id --query Status --output text 2>$null)
        if ($LASTEXITCODE -ne 0) { $status = 'Pending' }
        $status = "$status".Trim()
    } while (@('Pending', 'InProgress', 'Delayed') -contains $status)
    Aws ssm get-command-invocation --command-id $cmd --instance-id $id `
        --query '[StandardOutputContent,StandardErrorContent]' --output text | Write-Host
    if ($status -ne 'Success') {
        Remove-Item $params -ErrorAction SilentlyContinue
        throw "deployment of $rel failed on $node (rolled back there); the other nodes were not changed"
    }
}
Remove-Item $params -ErrorAction SilentlyContinue

$cur = [System.IO.Path]::GetTempFileName()
[System.IO.File]::WriteAllText($cur, $rel, (New-Object System.Text.UTF8Encoding($false)))
Aws s3 cp --only-show-errors $cur "s3://$bucket/releases/current" | Out-Null
Remove-Item $cur

$dns = (Aws ec2 describe-instances --instance-ids (Instance 'edge') --query 'Reservations[].Instances[].PublicDnsName' --output text).Trim()
& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'smoke-cloud.ps1') -Url "http://$dns"
if ($LASTEXITCODE -ne 0) { throw 'smoke test failed' }
Write-Host "release $rel deployed: http://$dns"
