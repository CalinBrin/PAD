#!/usr/bin/env bash
# smoke-cloud.sh <url>: checks the system running in AWS through its public
# entry point only (the smart proxy on the edge instance, HTTPS port 443, with
# the bearer token). The last step of every deployment (scripts/deploy.sh,
# CD job). Credentials: PAD_TOKEN and PAD_CA, or .pad/token and .pad/ca.crt
# (scripts/creds.sh).
set -u
P=${1:?usage: smoke-cloud.sh https://<edge public dns>}
LAB=$(cd "$(dirname "$0")/.." && pwd)
TOKEN=${PAD_TOKEN:-$(cat "$LAB/.pad/token" 2>/dev/null || true)}
CA=${PAD_CA:-$LAB/.pad/ca.crt}
[[ -n $TOKEN && -s $CA ]] || { echo "no token or CA certificate: run scripts/creds.sh" >&2; exit 2; }
ok=0
total=0
if [[ -t 1 ]]; then green=$'\e[32m' red=$'\e[31m' off=$'\e[0m'; else green='' red='' off=''; fi
check() { # name exit-code detail
	total=$((total + 1))
	if [ "$2" -eq 0 ]; then
		ok=$((ok + 1))
		echo "  ${green}[OK]${off}   $1  ${3:-}"
	else echo "  ${red}[FAIL]${off} $1  ${3:-}"; fi
}
hdr() { printf '%s' "$1" | tr -d '\r' | grep -i "^$2:" | head -1 | cut -d' ' -f2-; }
# api: curl through the public entry point, trusting the CA of the
# certificate and sending the token
api() { curl -s --max-time 10 --cacert "$CA" -H "Authorization: Bearer $TOKEN" "$@"; }
get() { api -i "$@"; }

echo "smoke test of $P"
echo "1. The proxy answers and the source nodes have seeded the warehouse"
code=000
for _ in $(seq 1 60); do
	code=$(api -o /dev/null -w '%{http_code}' --max-time 5 "$P/employees/emp-j-001")
	[ "$code" = 200 ] && break
	sleep 2
done
[ "$code" = 200 ]
check "GET /employees/emp-j-001 (HTTPS, certificate verified, token)" $? "HTTP $code"

echo "2. Only authenticated HTTPS is accepted"
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --cacert "$CA" "$P/employees/emp-j-001")
[ "$c" = 401 ]
check "without the token: 401" $? "HTTP $c"
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --cacert "$CA" -X POST -H 'Authorization: Bearer wrong-token' \
	-H 'Content-Type: application/json' --data '{"salary":1}' "$P/employees/emp-j-001")
[ "$c" = 401 ]
check "write with a wrong token: 401, nothing written" $? "HTTP $c"
host=${P#https://}
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${host%%/*}/employees/emp-j-001")
[ "$c" = 000 ]
check "plain HTTP (port 80) not reachable from the internet" $? "HTTP $c"

echo "3. Round robin over the 3 replicas (dw-1, dw-2 on dw-a; dw-3 on dw-b)"
# the source nodes poll through the proxy at a regular pace and take turns of
# the round robin too; requests sent at a regular pace as well can lock in
# phase with them and skip the same replica every time (seen: dw-3, dw-1,
# dw-3, dw-1, ...). A random pause breaks the lock; up to 30 requests.
seen=""
for _ in $(seq 1 30); do
	sleep "0.$((RANDOM % 5))$((RANDOM % 10))"
	u=$(hdr "$(get -H 'Cache-Control: no-cache' "$P/employees/emp-j-002")" X-Upstream)
	[ -n "$u" ] && seen=$(printf '%s\n%s\n' "$seen" "$u" | grep -v '^$' | sort -u)
	[ "$(printf '%s\n' "$seen" | grep -c .)" -ge 3 ] && break
done
seen=$(printf '%s\n' "$seen" | tr '\n' ' ')
[ "$(echo $seen | wc -w | tr -d ' ')" -eq 3 ]
check "requests spread over the 3 replicas" $? "$seen"

echo "4. Cache in Redis: MISS, then HIT"
r1=$(get -H 'Cache-Control: no-cache' "$P/employees/emp-j-003")
r2=$(get "$P/employees/emp-j-003")
[ "$(hdr "$r1" X-Cache)" = MISS ]
check "first GET reaches a replica" $? "X-Cache=$(hdr "$r1" X-Cache)"
[ "$(hdr "$r2" X-Cache)" = HIT ]
check "second GET served from the cache" $? "X-Cache=$(hdr "$r2" X-Cache) Age=$(hdr "$r2" Age)"

echo "5. JSON or XML, chosen by the client"
api -H 'Accept: application/xml' "$P/employees/emp-x-002" | grep -q '^<?xml'
check "Accept: application/xml gives XML" $?
l=$(api "$P/employees/?offset=1&limit=4")
printf '%s' "$l" | grep -q '"offset":1,"limit":4'
check "GET /employees/?offset=1&limit=4 (list from Cassandra)" $? "$(printf '%s' "$l" | grep -oE '"total":[0-9]+')"

echo "6. Write to Cassandra (POST with Idempotency-Key), read back"
salary=$((20000 + RANDOM % 70000))
key="smoke-$RANDOM$RANDOM"
post() { get -X POST -H "Idempotency-Key: $key" -H 'From: smoke-cloud' -H 'Content-Type: application/json' --data "{\"salary\":$salary}" "$P/employees/emp-x-003"; }
p1=$(post)
p2=$(post)
[ "$(hdr "$p1" X-Changed)" = true ]
check "POST applied" $? "salary=$salary upstream=$(hdr "$p1" X-Upstream)"
[ "$(hdr "$p2" Idempotent-Replayed)" = true ] && [ "$(hdr "$p2" X-Changed)" = false ]
check "same POST again: replayed, no new effect" $?
g=$(get "$P/employees/emp-x-003")
printf '%s' "$g" | grep -q "\"salary\":$salary"
check "GET after POST sees the new value (cache invalidated)" $? "X-Cache=$(hdr "$g" X-Cache)"

echo "7. Source node through the broker of Lab 1 (broker -> ingest -> proxy)"
b=""
for _ in $(seq 1 15); do
	b=$(api --max-time 5 "$P/employees/emp-b-001")
	printf '%s' "$b" | grep -q '"updated_by":"source-broker@' && break
	sleep 2
done
printf '%s' "$b" | grep -q '"updated_by":"source-broker@'
check "emp-b-001 written by source-broker" $? "$(printf '%s' "$b" | grep -oE '"updated_by":"[^"]*"')"

echo
if [ "$ok" -eq "$total" ]; then
	echo "${green}All $total checks passed.${off}"
	exit 0
fi
echo "${red}$ok of $total checks passed.${off}"
exit 1
