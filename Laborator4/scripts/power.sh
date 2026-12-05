#!/usr/bin/env bash
# power.sh on|off|status: pauses or resumes the whole system in AWS without
# deleting anything (terraform destroy deletes everything).
#
#   off     stops the 4 EC2 instances. The disks stay (data, installed release):
#           ~0.10 USD/day instead of ~1 USD/day.
#   on      starts them; every service starts by itself (systemd), Cassandra
#           first on db, the replicas retry until it answers. Fetches the API
#           token and the CA certificate (scripts/creds.sh), waits until the
#           application answers through the public address (HTTPS) and prints
#           it (the public address changes at every start).
#   status  state and address of each instance.
#
# Needs only the AWS CLI v2 (aws configure) and ssh. Windows: scripts\power.ps1.
set -euo pipefail
LAB=$(cd "$(dirname "$0")/.." && pwd)
export AWS_REGION=${AWS_REGION:-eu-north-1} AWS_PAGER=""
PROJECT=${PROJECT:-pad-lab4}

ids() { # ids <state,...>: instance ids of the project in these states
	aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" "Name=instance-state-name,Values=$1" \
		--query 'Reservations[].Instances[].InstanceId' --output text
}
status() {
	aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" \
		"Name=instance-state-name,Values=pending,running,stopping,stopped" \
		--query 'Reservations[].Instances[].[Tags[?Key==`Node`]|[0].Value,State.Name,InstanceType,PublicIpAddress]' \
		--output text | sort | awk '{printf "  %-5s %-9s %-10s %s\n", $1, $2, $3, ($4=="None"?"-":$4)}'
}
url() {
	local dns
	dns=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=edge" \
		"Name=instance-state-name,Values=running" --query 'Reservations[].Instances[].PublicDnsName' --output text)
	[[ -n $dns ]] && echo "https://$dns"
}
# code <url>: HTTP status of GET /employees/emp-j-001 with the token (000: no answer)
code() {
	curl -s -o /dev/null -w '%{http_code}' --max-time 5 --cacert "$LAB/.pad/ca.crt" \
		-H "Authorization: Bearer $(cat "$LAB/.pad/token" 2>/dev/null)" "$1/employees/emp-j-001" || true
}

case ${1:-status} in
off)
	set -- $(ids pending,running)
	if [[ $# -eq 0 ]]; then echo "already stopped"; status; exit 0; fi
	echo "stopping $# instances..."
	aws ec2 stop-instances --instance-ids "$@" >/dev/null
	aws ec2 wait instance-stopped --instance-ids "$@"
	echo "stopped (only the disks cost now, ~0.10 USD/day)"
	status
	;;
on)
	all=$(ids pending,running,stopping,stopped)
	[[ -n $all ]] || { echo "no instances: the infrastructure was destroyed, run terraform apply then scripts/deploy.sh" >&2; exit 1; }
	stopping=$(ids stopping)
	[[ -z $stopping ]] || aws ec2 wait instance-stopped --instance-ids $stopping
	# one at a time, db first: AWS sometimes has no free capacity for a type
	# (InsufficientInstanceCapacity); that instance is retried every 15 s for
	# up to 10 minutes while the others start
	pending=()
	for node in db dw-a dw-b edge; do
		id=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=$node" \
			"Name=instance-state-name,Values=stopped" --query 'Reservations[].Instances[].InstanceId' --output text)
		[[ -n $id ]] && pending+=("$node=$id")
	done
	for try in $(seq 1 40); do
		[[ ${#pending[@]} -eq 0 ]] && break
		left=()
		for p in "${pending[@]}"; do
			if err=$(aws ec2 start-instances --instance-ids "${p#*=}" 2>&1 >/dev/null); then
				echo "  ${p%%=*}: starting"
			elif grep -q InsufficientInstanceCapacity <<<"$err"; then
				left+=("$p")
			else
				echo "${p%%=*}: $err" >&2
				exit 1
			fi
		done
		pending=("${left[@]+"${left[@]}"}")
		if [[ ${#pending[@]} -gt 0 ]]; then
			echo "  AWS has no free capacity now for: ${pending[*]%%=*} (attempt $try/40, retrying in 15 s)"
			sleep 15
		fi
	done
	[[ ${#pending[@]} -eq 0 ]] || { echo "AWS had no capacity for ${pending[*]%%=*} for 10 minutes; try again later" >&2; exit 1; }
	aws ec2 wait instance-running --instance-ids $all
	status
	U=$(url)
	echo "fetching the API token and the CA certificate (scripts/creds.sh)..."
	"$LAB/scripts/creds.sh"
	echo "waiting for the application at $U (Cassandra starts in ~1-2 min)..."
	for _ in $(seq 1 60); do
		if [[ $(code "$U") == 200 ]]; then
			echo "ON: $U/employees/emp-j-001"
			echo "  curl --cacert .pad/ca.crt -H \"Authorization: Bearer \$(cat .pad/token)\" $U/employees/emp-j-001"
			exit 0
		fi
		sleep 5
	done
	echo "the instances run but the application does not answer yet; try: ./scripts/smoke-cloud.sh $U" >&2
	exit 1
	;;
status)
	status
	U=$(url) || true
	if [[ -n ${U:-} ]]; then
		c=$(code "$U")
		echo "application: $U (GET /employees/emp-j-001 with the token -> HTTP $c)"
		[[ -s $LAB/.pad/token ]] || echo "  no token yet: scripts/creds.sh"
	else
		echo "application: off"
	fi
	;;
*)
	echo "usage: $0 on|off|status" >&2
	exit 2
	;;
esac
