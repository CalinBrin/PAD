#!/usr/bin/env bash
# register.sh [url]: registers server.py in Claude Desktop with the current
# address of the gateway. The edge address changes at every `power.sh on`, so
# run this after it, then quit Claude Desktop completely (Cmd+Q) and reopen it.
# Without an argument the address is read from AWS (instance edge, running).
set -euo pipefail
cd "$(dirname "$0")"
url=${1:-}
if [[ -z $url ]]; then
	dns=$(AWS_PAGER="" aws ec2 describe-instances --region "${AWS_REGION:-eu-north-1}" \
		--filters "Name=tag:Project,Values=pad-lab4" "Name=tag:Node,Values=edge" "Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].PublicDnsName' --output text)
	[[ -n $dns ]] || { echo "edge is not running: ../scripts/power.sh on" >&2; exit 1; }
	url="http://$dns"
fi
curl -sf -o /dev/null --max-time 10 "$url/employees?limit=1" || { echo "the gateway at $url does not answer" >&2; exit 1; }
uv run mcp install server.py -v "GATEWAY_URL=$url"
echo "registered with GATEWAY_URL=$url; quit Claude Desktop (Cmd+Q) and open it again"
