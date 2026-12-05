# Checks the system running in AWS through its public entry point only (the
# smart proxy on the edge instance, HTTPS port 443, bearer token). Same checks
# as smoke-cloud.sh. Token and CA: .pad\ (scripts\creds.ps1).
# Usage (Windows):  powershell -ExecutionPolicy Bypass -File scripts\smoke-cloud.ps1 -Url https://<edge public dns>
#       (pwsh):     pwsh scripts/smoke-cloud.ps1 -Url https://<edge public dns>
param([Parameter(Mandatory = $true)][string]$Url)
. (Join-Path $PSScriptRoot 'lib.ps1')
$P = $Url.TrimEnd('/')
Use-ApiCreds
$script:NullFile = '/dev/null'
# NoAuth: curl trusting the CA but without the token; returns the HTTP status
function NoAuth([string[]]$Extra) {
    $a = @('-s', '-o', $script:NullFile, '-w', '%{http_code}', '--max-time', '10', '--cacert', $script:ApiCa)
    if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $a += '--ssl-no-revoke' }
    "$(& $script:Curl @($a + $Extra))"
}
if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $script:NullFile = 'NUL' }

$ok = 0; $total = 0
function Check([string]$Name, [bool]$Cond, [string]$Detail = '') {
    $script:total++
    if ($Cond) { $script:ok++; Write-Host ('  [OK]   ' + $Name + '  ' + $Detail) -ForegroundColor Green }
    else { Write-Host ('  [FAIL] ' + $Name + '  ' + $Detail) -ForegroundColor Red }
}

Write-Host "smoke test of $P"
Write-Host '1. The proxy answers and the source nodes have seeded the warehouse'
$r = $null
for ($i = 0; $i -lt 60; $i++) {
    $r = Http GET "$P/employees/emp-j-001"
    if ($r.Status -eq 200) { break }
    Start-Sleep -Seconds 2
}
Check 'GET /employees/emp-j-001 (HTTPS, certificate verified, token)' ($r.Status -eq 200) ('HTTP ' + $r.Status)

Write-Host '2. Only authenticated HTTPS is accepted'
$c = NoAuth @("$P/employees/emp-j-001")
Check 'without the token: 401' ($c -eq '401') "HTTP $c"
[System.IO.File]::WriteAllText($script:TmpBody, '{"salary":1}', $script:Utf8)
$c = NoAuth @('-X', 'POST', '-H', 'Authorization: Bearer wrong-token', '-H', 'Content-Type: application/json', '--data-binary', ('@' + $script:TmpBody), "$P/employees/emp-j-001")
Check 'write with a wrong token: 401, nothing written' ($c -eq '401') "HTTP $c"
$hostName = ([uri]$P).Host
$c = "$(& $script:Curl -s -o $script:NullFile -w '%{http_code}' --max-time 5 "http://$hostName/employees/emp-j-001")"
Check 'plain HTTP (port 80) not reachable from the internet' ($c -eq '000') "HTTP $c"

Write-Host '3. Round robin over the 3 replicas (dw-1, dw-2 on dw-a; dw-3 on dw-b)'
$seen = @{}
# the source nodes poll through the proxy at a regular pace and take turns of
# the round robin too; requests sent at a regular pace as well can lock in
# phase with them and skip the same replica every time. A random pause breaks
# the lock; up to 30 requests.
for ($i = 0; $i -lt 30 -and $seen.Count -lt 3; $i++) {
    Start-Sleep -Milliseconds (Get-Random -Minimum 0 -Maximum 500)
    $u = Hdr (Http GET "$P/employees/emp-j-002" '' @{ 'Cache-Control' = 'no-cache' }) 'x-upstream'
    if ($u) { $seen[$u] = $true }
}
Check 'requests spread over the 3 replicas' ($seen.Count -eq 3) (($seen.Keys | Sort-Object) -join ' ')

Write-Host '4. Cache in Redis: MISS, then HIT'
$r1 = Http GET "$P/employees/emp-j-003" '' @{ 'Cache-Control' = 'no-cache' }
$r2 = Http GET "$P/employees/emp-j-003"
Check 'first GET reaches a replica' ((Hdr $r1 'x-cache') -eq 'MISS') ('X-Cache=' + (Hdr $r1 'x-cache'))
Check 'second GET served from the cache' ((Hdr $r2 'x-cache') -eq 'HIT') ('X-Cache=' + (Hdr $r2 'x-cache') + ' Age=' + (Hdr $r2 'age'))

Write-Host '5. JSON or XML, chosen by the client'
$x = Http GET "$P/employees/emp-x-002" '' @{ 'Accept' = 'application/xml' }
Check 'Accept: application/xml gives XML' ($x.Body.StartsWith('<?xml'))
$l = Http GET "$P/employees/?offset=1&limit=4"
Check 'GET /employees/?offset=1&limit=4 (list from Cassandra)' ($l.Body -match '"offset":1,"limit":4') ([regex]::Match($l.Body, '"total":\d+').Value)

Write-Host '6. Write to Cassandra (POST with Idempotency-Key), read back'
$salary = Get-Random -Minimum 20000 -Maximum 90000
$key = 'smoke-' + [guid]::NewGuid().ToString('N')
$h = @{ 'Idempotency-Key' = $key; 'From' = 'smoke-cloud' }
$p1 = Http POST "$P/employees/emp-x-003" ('{"salary":' + $salary + '}') $h
$p2 = Http POST "$P/employees/emp-x-003" ('{"salary":' + $salary + '}') $h
Check 'POST applied' ((Hdr $p1 'x-changed') -eq 'true') ("salary=$salary upstream=" + (Hdr $p1 'x-upstream'))
Check 'same POST again: replayed, no new effect' ((Hdr $p2 'idempotent-replayed') -eq 'true' -and (Hdr $p2 'x-changed') -eq 'false')
$g = Http GET "$P/employees/emp-x-003"
Check 'GET after POST sees the new value (cache invalidated)' ($g.Body -match ('"salary":' + $salary)) ('X-Cache=' + (Hdr $g 'x-cache'))

Write-Host '7. Source node through the broker of Lab 1 (broker -> ingest -> proxy)'
$b = $null
for ($i = 0; $i -lt 15; $i++) {
    $b = Http GET "$P/employees/emp-b-001"
    if ($b.Body -match '"updated_by":"source-broker@') { break }
    Start-Sleep -Seconds 2
}
Check 'emp-b-001 written by source-broker' ($b.Body -match '"updated_by":"source-broker@') ([regex]::Match($b.Body, '"updated_by":"[^"]*"').Value)

Write-Host ''
if ($ok -eq $total) { Write-Host "All $total checks passed." -ForegroundColor Green; exit 0 }
Write-Host "$ok of $total checks passed." -ForegroundColor Red
exit 1
