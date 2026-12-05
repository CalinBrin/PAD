#!/usr/bin/env bash
# register.sh [url]: registers server.py in Claude Desktop with the current
# address of the gateway (HTTPS), the API token and the CA certificate of the
# project. The edge address changes at every `power.sh on`, so run this after
# it, then quit Claude Desktop completely (Cmd+Q) and reopen it.
# Without an argument the address is read from AWS (instance edge, running).
# Token and CA: ../.pad/ (../scripts/creds.sh fetches them over SSH).
set -euo pipefail
cd "$(dirname "$0")"
PAD=$(cd .. && pwd)/.pad
url=${1:-}
if [[ -z $url ]]; then
	dns=$(AWS_PAGER="" aws ec2 describe-instances --region "${AWS_REGION:-eu-north-1}" \
		--filters "Name=tag:Project,Values=pad-lab4" "Name=tag:Node,Values=edge" "Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].PublicDnsName' --output text)
	[[ -n $dns ]] || { echo "edge is not running: ../scripts/power.sh on" >&2; exit 1; }
	url="https://$dns"
fi
[[ -s $PAD/token && -s $PAD/ca.crt ]] || ../scripts/creds.sh
token=$(cat "$PAD/token")
curl -sf -o /dev/null --max-time 10 --cacert "$PAD/ca.crt" -H "Authorization: Bearer $token" "$url/employees?limit=1" ||
	{ echo "the gateway at $url does not answer with this token (try ../scripts/creds.sh)" >&2; exit 1; }
# the token goes to the local configuration of Claude Desktop only (as the
# assignment shows: mcp install -v API_TOKEN=...); never into Git
uv run mcp install server.py -v "GATEWAY_URL=$url" -v "API_TOKEN=$token" -v "GATEWAY_CA=$PAD/ca.crt" >/dev/null
echo "registered with GATEWAY_URL=$url (token and CA from $PAD); quit Claude Desktop (Cmd+Q) and open it again"
