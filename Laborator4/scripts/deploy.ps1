# Builds the current commit and installs it on the EC2 instances, like
# deploy.sh: build -> SSH with a key valid 60 s through the EC2 Instance
# Connect Endpoint (ssh-lib.ps1; no SSH port open to the internet) -> for
# dw-a, dw-b, edge: copy the release, `sudo pad-deploy <release>` (one node at
# a time, stop at the first failure) -> token and CA from edge (.pad\) ->
# smoke test of the public URL (HTTPS, bearer token).
# Usage: powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1 [-Release <name>]
# Needs Go, the AWS CLI v2 (aws configure), OpenSSH (ssh, scp, ssh-keygen:
# built into Windows 10+) and `terraform apply` done once.
param([string]$Release = '')
# 'Continue': in Windows PowerShell 5.1 'Stop' turns the stderr of native
# commands into errors; failures are detected with $LASTEXITCODE instead
$ErrorActionPreference = 'Continue'
$Nodes = @('dw-a', 'dw-b', 'edge')
$Lab = Split-Path -Parent $PSScriptRoot

# the PowerShell running this script (powershell.exe on Windows, pwsh elsewhere)
$PS = (Get-Process -Id $PID).Path

$art = (& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build.ps1') -Release $Release | Select-Object -Last 1)
if ($LASTEXITCODE -ne 0) { throw 'build failed' }
$rel = Split-Path -Leaf (Split-Path -Parent $art)

. (Join-Path $PSScriptRoot 'ssh-lib.ps1')
if (-not (Describe 'edge' 'InstanceId')) { throw 'no running edge instance: terraform apply (or scripts\power.ps1 on) first' }
$edgeDns = Describe 'edge' 'PublicDnsName'

try {
    Write-Host "release $rel -> $Project (edge $edgeDns)"
    # a new instance finishes its first boot (packages, Cassandra) before anything else
    foreach ($node in @('db') + $Nodes) {
        if (-not (Remote $node "cloud-init status --wait >/dev/null; echo '  ${node}: ready'")) { throw "${node}: not ready" }
    }
    $tgz = Join-Path $SshTmp "$rel.tar.gz"
    Copy-Item $art $tgz
    Copy-Item "$art.sha256" "$tgz.sha256"
    foreach ($node in $Nodes) {
        Write-Host "== $node"
        Copy-ToNode $node @($tgz, "$tgz.sha256")
        if (-not (Remote $node "sudo pad-deploy $rel")) {
            throw "deployment of $rel failed on $node (rolled back there); the other nodes were not changed"
        }
    }
    Fetch-Creds (Join-Path $Lab '.pad')
} finally {
    Remove-SshKey
}

& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'smoke-cloud.ps1') -Url "https://$edgeDns"
if ($LASTEXITCODE -ne 0) { throw 'smoke test failed' }
Write-Host "release $rel deployed: https://$edgeDns (token and CA: $Lab\.pad)"
