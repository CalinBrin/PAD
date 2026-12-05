# ssh-lib.ps1, dot-sourced by deploy.ps1 and creds.ps1 (like ssh-lib.sh): SSH
# to the instances of the project with no SSH port open to the internet.
#   - a new key pair for this run only; EC2 Instance Connect pushes its public
#     half to an instance for 60 s before each connection
#   - the connection is a tunnel opened by the AWS API through the EC2
#     Instance Connect Endpoint of the VPC (aws ec2-instance-connect
#     open-tunnel, as ProxyCommand); port 22 accepts that endpoint only
# Needs the AWS CLI v2 (aws configure) and OpenSSH (built into Windows 10+).
# Call Remove-SshKey at the end.

if (-not $env:AWS_REGION) { $env:AWS_REGION = 'eu-north-1' }
$env:AWS_PAGER = ''
$script:Project = 'pad-lab4'
if ($env:PROJECT) { $script:Project = $env:PROJECT }

function Aws {
    $out = & aws @args
    if ($LASTEXITCODE -ne 0) { throw "aws $($args -join ' ') failed" }
    return $out
}

# Describe: one field of the running instance tagged Node=<node>
function Describe([string]$Node, [string]$Field) {
    "$(Aws ec2 describe-instances --filters "Name=tag:Project,Values=$script:Project" "Name=tag:Node,Values=$Node" `
        'Name=instance-state-name,Values=running' --query "Reservations[].Instances[].$Field" --output text)".Trim()
}

$script:SshTmp = Join-Path ([System.IO.Path]::GetTempPath()) ('pad-lab4-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $script:SshTmp | Out-Null
$script:SshKey = Join-Path $script:SshTmp 'key'
# an empty passphrase: Windows PowerShell 5.1 drops an empty native argument,
# so '""' is passed there; pwsh passes '' correctly
if ($PSVersionTable.PSEdition -eq 'Desktop') { & ssh-keygen -q -t ed25519 -N '""' -C 'pad-lab4-deploy' -f $script:SshKey }
else { & ssh-keygen -q -t ed25519 -N '' -C 'pad-lab4-deploy' -f $script:SshKey }
if (-not (Test-Path $script:SshKey)) { throw 'ssh-keygen failed' }
$script:PubUri = 'file://' + ($script:SshKey.Replace('\', '/')) + '.pub'
# the host name given to ssh is the instance id (%h): the tunnel opens to it
$script:Ssh = @('-i', $script:SshKey, '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20',
    '-o', 'ServerAliveInterval=15', '-o', 'StrictHostKeyChecking=accept-new',
    '-o', ('UserKnownHostsFile=' + (Join-Path $script:SshTmp 'known_hosts')), '-o', 'LogLevel=ERROR',
    '-o', 'ProxyCommand=aws ec2-instance-connect open-tunnel --instance-id %h')

function Remove-SshKey { Remove-Item -Recurse -Force $script:SshTmp -ErrorAction SilentlyContinue }

# Target: pushes the key to the node for 60 s; returns ec2-user@<instance id>
function Target([string]$Node) {
    $id = Describe $Node 'InstanceId'
    if (-not $id) { throw "no running instance for ${Node} (scripts\power.ps1 on, or terraform apply)" }
    Aws ec2-instance-connect send-ssh-public-key --instance-id $id --instance-os-user ec2-user `
        --ssh-public-key $script:PubUri --query Success --output text | Out-Null
    return "ec2-user@$id"
}

# Wait-Ssh: until the node accepts SSH (a new instance is still booting)
function Wait-Ssh([string]$Node) {
    for ($i = 1; $i -le 10; $i++) {
        & ssh @script:Ssh (Target $Node) true 2>$null
        if ($LASTEXITCODE -eq 0) { return }
        Write-Host "  ${Node}: SSH not ready yet (attempt $i)"
        Start-Sleep -Seconds 10
    }
    throw "${Node}: no SSH connection"
}

# Remote: runs a command on the node; its output goes to the console
function Remote([string]$Node, [string]$Command) {
    Wait-Ssh $Node
    & ssh @script:Ssh (Target $Node) $Command
    return ($LASTEXITCODE -eq 0)
}

# Remote-Output: runs a command on the node and returns its output
function Remote-Output([string]$Node, [string]$Command) {
    Wait-Ssh $Node
    $out = & ssh @script:Ssh (Target $Node) $Command
    if ($LASTEXITCODE -ne 0) { throw "${Node}: $Command failed" }
    return (@($out) -join "`n")
}

function Copy-ToNode([string]$Node, [string[]]$Files) {
    & scp -q @script:Ssh @Files ((Target $Node) + ':/opt/pad/incoming/')
    if ($LASTEXITCODE -ne 0) { throw "copy to $Node failed" }
}

# Fetch-Creds: the CA certificate and the API token from edge (generated
# there by pad-secrets) -> <dir>\ca.crt, <dir>\token
function Fetch-Creds([string]$Dir) {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $ca = Remote-Output 'edge' 'sudo cat /etc/pad/tls/ca.crt'
    $token = (Remote-Output 'edge' "sudo sed -n 's/^PROXY_TOKEN=//p' /etc/pad/security.env").Trim()
    if ($ca -notmatch 'BEGIN CERTIFICATE' -or -not $token) { throw 'edge has no token or certificate yet (pad-secrets did not run)' }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $Dir 'ca.crt'), ($ca + "`n"), $utf8)
    [System.IO.File]::WriteAllText((Join-Path $Dir 'token'), $token, $utf8)
}
