# Pauses or resumes the whole system in AWS without deleting anything, like
# power.sh:
#   off     stops the 4 EC2 instances (disks stay: ~0.10 USD/day)
#   on      starts them, waits until the application answers, prints its address
#   status  state and address of each instance
# Usage: powershell -ExecutionPolicy Bypass -File scripts\power.ps1 on|off|status
# Needs only the AWS CLI (aws configure).
param([ValidateSet('on', 'off', 'status')][string]$Action = 'status')
$ErrorActionPreference = 'Continue'
if (-not $env:AWS_REGION) { $env:AWS_REGION = 'eu-north-1' }
$env:AWS_PAGER = ''
$Project = 'pad-lab4'
$Curl = 'curl'
if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $Curl = 'curl.exe' }

function Ids([string]$States) {
    $out = & aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" "Name=instance-state-name,Values=$States" `
        --query 'Reservations[].Instances[].InstanceId' --output text
    @("$out".Split(@(" ", "`t", "`r", "`n"), [System.StringSplitOptions]::RemoveEmptyEntries))
}
function Show-Status {
    $rows = & aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" `
        'Name=instance-state-name,Values=pending,running,stopping,stopped' `
        --query 'Reservations[].Instances[].[Tags[?Key==`Node`]|[0].Value,State.Name,InstanceType,PublicIpAddress]' --output text
    $rows | Sort-Object | ForEach-Object { $f = $_ -split "`t"; '  {0,-5} {1,-9} {2,-10} {3}' -f $f[0], $f[1], $f[2], ($f[3] -replace 'None', '-') }
}
function Url {
    $dns = "$(& aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" 'Name=tag:Node,Values=edge' `
        'Name=instance-state-name,Values=running' --query 'Reservations[].Instances[].PublicDnsName' --output text)".Trim()
    if ($dns) { return "http://$dns" } return ''
}
function Code([string]$U) { "$(& $Curl -s -o NUL -w '%{http_code}' --max-time 5 "$U/employees/emp-j-001" 2>$null)" }
if (-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows)) {
    function Code([string]$U) { "$(& $Curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$U/employees/emp-j-001" 2>$null)" }
}

switch ($Action) {
    'off' {
        $ids = Ids 'pending,running'
        if ($ids.Count -eq 0) { Write-Host 'already stopped'; Show-Status; exit 0 }
        Write-Host "stopping $($ids.Count) instances..."
        & aws ec2 stop-instances --instance-ids @ids | Out-Null
        & aws ec2 wait instance-stopped --instance-ids @ids
        Write-Host 'stopped (only the disks cost now, ~0.10 USD/day)'
        Show-Status
    }
    'on' {
        $all = Ids 'pending,running,stopping,stopped'
        if ($all.Count -eq 0) { Write-Host 'no instances: the infrastructure was destroyed, run terraform apply then scripts\deploy.ps1'; exit 1 }
        $stopping = Ids 'stopping'
        if ($stopping.Count -gt 0) { & aws ec2 wait instance-stopped --instance-ids @stopping }
        # one at a time, db first: AWS sometimes has no free capacity for a type
        # (InsufficientInstanceCapacity); that instance is retried every 15 s
        # for up to 10 minutes while the others start
        $pending = [ordered]@{}
        foreach ($node in @('db', 'dw-a', 'dw-b', 'edge')) {
            $id = "$(& aws ec2 describe-instances --filters "Name=tag:Project,Values=$Project" "Name=tag:Node,Values=$node" `
                'Name=instance-state-name,Values=stopped' --query 'Reservations[].Instances[].InstanceId' --output text)".Trim()
            if ($id) { $pending[$node] = $id }
        }
        for ($try = 1; $try -le 40 -and $pending.Count -gt 0; $try++) {
            foreach ($node in @($pending.Keys)) {
                $err = & aws ec2 start-instances --instance-ids $pending[$node] 2>&1
                if ($LASTEXITCODE -eq 0) { Write-Host "  ${node}: starting"; $pending.Remove($node) }
                elseif ("$err" -notmatch 'InsufficientInstanceCapacity') { Write-Host "${node}: $err" -ForegroundColor Red; exit 1 }
            }
            if ($pending.Count -gt 0) {
                Write-Host ("  AWS has no free capacity now for: " + (@($pending.Keys) -join ' ') + " (attempt $try/40, retrying in 15 s)")
                Start-Sleep -Seconds 15
            }
        }
        if ($pending.Count -gt 0) { Write-Host ('AWS had no capacity for ' + (@($pending.Keys) -join ' ') + ' for 10 minutes; try again later') -ForegroundColor Red; exit 1 }
        & aws ec2 wait instance-running --instance-ids @all
        Show-Status
        $u = Url
        Write-Host "waiting for the application at $u (Cassandra starts in ~1-2 min)..."
        for ($i = 0; $i -lt 60; $i++) {
            if ((Code $u) -eq '200') { Write-Host "ON: $u/employees/emp-j-001" -ForegroundColor Green; exit 0 }
            Start-Sleep -Seconds 5
        }
        Write-Host "the instances run but the application does not answer yet; try scripts\smoke-cloud.ps1 -Url $u" -ForegroundColor Red
        exit 1
    }
    'status' {
        Show-Status
        $u = Url
        if ($u) { Write-Host ("application: $u (GET /employees/emp-j-001 -> HTTP " + (Code $u) + ')') } else { Write-Host 'application: off' }
    }
}
