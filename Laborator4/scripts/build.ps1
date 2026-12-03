# Builds the release binaries for the EC2 instances (linux/arm64) and packs
# them, like build.sh:
#   dist\<release>\pad-linux-arm64.tar.gz (+ .sha256)
# release: the Git commit (12 characters), "-dirty" with uncommitted changes.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\build.ps1 [-Release <name>]
# Needs Go and tar.exe (Windows 10 1803+). Prints the archive path last.
param([string]$Release = '')
# 'Continue': in Windows PowerShell 5.1 'Stop' turns the stderr of native
# commands into errors; failures are detected with $LASTEXITCODE instead
$ErrorActionPreference = 'Continue'
$Lab = Split-Path -Parent $PSScriptRoot
$Lab1 = Join-Path (Split-Path -Parent $Lab) 'Laborator1'

if ($Release -eq '') {
    $Release = (& git -C $Lab rev-parse --short=12 HEAD).Trim()
    if (& git -C $Lab status --porcelain) { $Release = "$Release-dirty" }
}
if ($Release -notmatch '^[0-9A-Za-z._-]+$') { throw "invalid release name: $Release" }

$Out = Join-Path (Join-Path $Lab 'dist') $Release
$Stage = Join-Path $Out 'stage'
if (Test-Path $Out) { Remove-Item -Recurse -Force $Out }
New-Item -ItemType Directory -Force (Join-Path $Stage 'bin') | Out-Null

$env:CGO_ENABLED = '0'; $env:GOOS = 'linux'; $env:GOARCH = 'arm64'
$ld = "-s -w -X pad-lab4/src/common/logx.Version=$Release"
Write-Host "building release $Release (linux/arm64)"
$targets = [ordered]@{ proxy = './src/proxy'; datawarehouse = './src/datawarehouse'; 'source-node' = './src/source-node'
    ingest = './src/ingest'; client = './src/client'; loadgen = './src/loadgen' }
try {
    Push-Location $Lab
    foreach ($name in $targets.Keys) {
        & go build -trimpath -ldflags $ld -o (Join-Path $Stage "bin/$name") $targets[$name]
        if ($LASTEXITCODE -ne 0) { throw "go build $name failed" }
    }
    Pop-Location
    Push-Location $Lab1
    & go build -trimpath -ldflags '-s -w' -o (Join-Path $Stage 'bin/broker') ./src/integration-service
    if ($LASTEXITCODE -ne 0) { throw 'go build broker failed' }
    Pop-Location
} finally {
    Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED -ErrorAction SilentlyContinue
}
[System.IO.File]::WriteAllText((Join-Path $Stage 'RELEASE'), "$Release`n", (New-Object System.Text.UTF8Encoding($false)))
# the systemd unit and the deploy script travel with the release (pad-deploy
# installs them); LF line endings for Linux whatever the Git checkout did
$deploy = Join-Path $Stage 'deploy'
New-Item -ItemType Directory $deploy | Out-Null
foreach ($f in @('pad@.service', 'pad-deploy.sh')) {
    $text = [System.IO.File]::ReadAllText((Join-Path $Lab "infra/terraform/files/$f")) -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText((Join-Path $deploy $f), $text, (New-Object System.Text.UTF8Encoding($false)))
}

$Art = 'pad-linux-arm64.tar.gz'
& tar -czf (Join-Path $Out $Art) -C $Stage bin deploy RELEASE
if ($LASTEXITCODE -ne 0) { throw 'tar failed' }
$hash = (Get-FileHash -Algorithm SHA256 (Join-Path $Out $Art)).Hash.ToLower()
[System.IO.File]::WriteAllText((Join-Path $Out "$Art.sha256"), "$hash  $Art`n", (New-Object System.Text.UTF8Encoding($false)))
Remove-Item -Recurse -Force $Stage
Join-Path $Out $Art
