#!/usr/bin/env bash
# demo-cloud.sh [log file]: a whole virtual machine of the system stops while
# a client keeps sending requests. The EC2 instance dw-b (replica dw-3) is
# stopped through the AWS API, then started again.
#
# Expected: no failed request (the proxy retries on another replica, then its
# health check takes dw-3 out of the rotation); dw-1 and dw-2 serve alone; once
# dw-b runs again its service starts by itself (systemd) and dw-3 is back in the
# rotation. The log goes to docs/evidence/ (default cloud-instance-down.log).
set -u
LAB=$(cd "$(dirname "$0")/.." && pwd)
export AWS_REGION=${AWS_REGION:-eu-north-1} AWS_PAGER=""
PROJECT=${PROJECT:-pad-lab4}
LOG=${1:-$LAB/docs/evidence/cloud-instance-down.log}
mkdir -p "$(dirname "$LOG")"

describe() {
	aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=$1" \
		"Name=instance-state-name,Values=pending,running,stopping,stopped" --query "Reservations[].Instances[].$2" --output text
}
P="https://$(describe edge PublicDnsName)"
# the API needs the token and trusts the private CA (scripts/creds.sh)
[[ -s $LAB/.pad/token && -s $LAB/.pad/ca.crt ]] || "$LAB/scripts/creds.sh" >/dev/null
TOKEN=$(cat "$LAB/.pad/token")
DWB=$(describe dw-b InstanceId)
now() { date -u +%H:%M:%S; }
say() { echo "$(now)  $*" | tee -a "$LOG"; }

# traffic <seconds>: one GET every 0.5 s, one line per request
traffic() {
	local end=$((SECONDS + $1)) h code up att
	while ((SECONDS < end)); do
		h=$(curl -s -o /dev/null -D - --max-time 10 --cacert "$LAB/.pad/ca.crt" -H "Authorization: Bearer $TOKEN" \
			-H 'Cache-Control: no-cache' -H 'X-Correlation-ID: demo-instance-down' \
			-w 'code:%{http_code}\n' "$P/employees/emp-j-00$((RANDOM % 9 + 1))" | tr -d '\r')
		code=$(sed -n 's/^code://p' <<<"$h")
		up=$(sed -n 's/^[Xx]-[Uu]pstream: //p' <<<"$h")
		att=$(sed -n 's/^[Xx]-[Aa]ttempts: //p' <<<"$h")
		echo "$(now)  GET -> HTTP $code upstream=${up:--} attempts=${att:-1}" >>"$LOG"
		sleep 0.5
	done
}
summary() { # summary <from line>
	tail -n +"$1" "$LOG" | grep ' GET -> ' | awk '{print $4, $5, $6}' | sort | uniq -c | sed 's/^/     /' | tee -a "$LOG"
}

: >"$LOG"
say "== demo: the EC2 instance dw-b (replica dw-3) stops under traffic; proxy $P"
say "1. before: 20 s of traffic"
n=$(wc -l <"$LOG"); traffic 20; summary "$((n + 1))"

say "2. aws ec2 stop-instances dw-b ($DWB), traffic continues"
aws ec2 stop-instances --instance-ids "$DWB" --query 'StoppingInstances[0].CurrentState.Name' --output text | sed "s/^/$(now)  dw-b: /" | tee -a "$LOG"
n=$(wc -l <"$LOG"); traffic 60; summary "$((n + 1))"
say "   dw-b state: $(describe dw-b State.Name)"

say "3. aws ec2 start-instances dw-b, traffic continues until dw-3 answers again"
aws ec2 wait instance-stopped --instance-ids "$DWB"
aws ec2 start-instances --instance-ids "$DWB" --query 'StartingInstances[0].CurrentState.Name' --output text | sed "s/^/$(now)  dw-b: /" | tee -a "$LOG"
n=$(wc -l <"$LOG")
for _ in $(seq 1 24); do
	traffic 10
	tail -n 20 "$LOG" | grep -q 'upstream=dw-3' && break
done
summary "$((n + 1))"
say "   first answer of dw-3 again: $(tail -n +"$((n + 1))" "$LOG" | grep -m1 'upstream=dw-3' | cut -c1-8)"

failed=$(grep ' GET -> ' "$LOG" | grep -vc 'HTTP 200')
total=$(grep -c ' GET -> ' "$LOG")
say "== result: $total requests, $failed not answered with 200"
[ "$failed" -eq 0 ]
