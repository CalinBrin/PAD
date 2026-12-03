# Builds the current commit and installs it on the EC2 instances, like
# deploy.sh: build -> new SSH key for this run -> for dw-a, dw-b, edge: push
# the key for 60 s (EC2 Instance Connect), copy the release over SSH (through
# edge), `sudo pad-deploy <release>` (one node at a time, stop at the first
# failure) -> smoke test of the public URL.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1 [-Release <name>]
# Needs Go, the AWS CLI (aws configure), OpenSSH (ssh, scp, ssh-keygen: built
# into Windows 10+) and `terraform apply` done once.
param([string]$Release = '')
# 'Continue': in Windows PowerShell 5.1 'Stop' turns the stderr of native
# commands into errors; failures are detected with $LASTEXITCODE instead
$ErrorActionPreference = 'Continue'
if (-not $env:AWS_REGION) { $env:AWS_REGION = 'eu-north-1' }
$env:AWS_PAGER = ''
$Project = 'pad-lab4'
if ($env:PROJECT) { $Project = $env:PROJECT }
$Nodes = @('dw-a', 'dw-b', 'edge')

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

function Describe([string]$Node, [string]$Field) {
    "$(Aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" "Name=tag:Node,Values=$Node" `
        'Name=instance-state-name,Values=running' --query "Reservations[].Instances[].$Field" --output text)".Trim()
}

$edgeId = Describe 'edge' 'InstanceId'
if (-not $edgeId) { throw 'no running edge instance: terraform apply first' }
$edgeIp = Describe 'edge' 'PublicIpAddress'
$edgeDns = Describe 'edge' 'PublicDnsName'

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('pad-lab4-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
$key = Join-Path $tmp 'key'
# an empty passphrase: Windows PowerShell 5.1 drops an empty native argument,
# so '""' is passed there; pwsh passes '' correctly
if ($PSVersionTable.PSEdition -eq 'Desktop') { & ssh-keygen -q -t ed25519 -N '""' -C 'pad-lab4-deploy' -f $key }
else { & ssh-keygen -q -t ed25519 -N '' -C 'pad-lab4-deploy' -f $key }
if (-not (Test-Path $key)) { throw 'ssh-keygen failed' }
$pubUri = 'file://' + ($key.Replace('\', '/')) + '.pub'
$known = Join-Path $tmp 'known_hosts'
$ssh = @('-i', $key, '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10',
    '-o', 'ServerAliveInterval=15', '-o', 'StrictHostKeyChecking=accept-new', '-o', "UserKnownHostsFile=$known", '-o', 'LogLevel=ERROR')

function Push([string]$Id) {
    Aws ec2-instance-connect send-ssh-public-key --instance-id $Id --instance-os-user ec2-user `
        --ssh-public-key $pubUri --query Success --output text | Out-Null
}

# Connect: pushes the key; returns the target and the extra ssh options of a node
function Connect([string]$Node) {
    $id = Describe $Node 'InstanceId'
    if (-not $id) { throw "no running instance for ${Node}: terraform apply first" }
    Push $edgeId
    if ($Node -eq 'edge') { return @{ Target = "ec2-user@$edgeIp"; Jump = @() } }
    Push $id
    $ip = Describe $Node 'PrivateIpAddress'
    $proxy = 'ProxyCommand=ssh ' + (($ssh | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ') + " -W %h:%p ec2-user@$edgeIp"
    return @{ Target = "ec2-user@$ip"; Jump = @('-o', $proxy) }
}

function Remote([string]$Node, [string]$Command) {
    for ($i = 1; $i -le 10; $i++) {
        $c = Connect $Node
        & ssh @ssh @($c.Jump) $c.Target true 2>$null
        if ($LASTEXITCODE -eq 0) {
            $c = Connect $Node
            & ssh @ssh @($c.Jump) $c.Target $Command
            return ($LASTEXITCODE -eq 0)
        }
        Write-Host "  ${Node}: SSH not ready yet (attempt $i)"
        Start-Sleep -Seconds 10
    }
    return $false
}

try {
    Write-Host "release $rel -> $Project (edge $edgeIp)"
    foreach ($node in @('db') + $Nodes) {
        if (-not (Remote $node "cloud-init status --wait >/dev/null; echo '  ${node}: ready'")) { throw "${node}: no SSH connection" }
    }
    $tgz = Join-Path $tmp "$rel.tar.gz"
    Copy-Item $art $tgz
    Copy-Item "$art.sha256" "$tgz.sha256"
    foreach ($node in $Nodes) {
        Write-Host "== $node"
        $c = Connect $node
        & scp -q @ssh @($c.Jump) $tgz "$tgz.sha256" ($c.Target + ':/opt/pad/incoming/')
        if ($LASTEXITCODE -ne 0) { throw "copy to $node failed" }
        if (-not (Remote $node "sudo pad-deploy $rel")) {
            throw "deployment of $rel failed on $node (rolled back there); the other nodes were not changed"
        }
    }
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'smoke-cloud.ps1') -Url "http://$edgeDns"
if ($LASTEXITCODE -ne 0) { throw 'smoke test failed' }
Write-Host "release $rel deployed: http://$edgeDns"
