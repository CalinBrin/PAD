#!/usr/bin/env bash
# deploy.sh [release]: builds the current commit and installs it on the EC2
# instances. The same script is the CD step of GitHub Actions
# (.github/workflows/lab4.yml).
#
#   1. scripts/build.sh                 binaries + SHA-256
#   2. SSH with a key valid 60 s, through the EC2 Instance Connect Endpoint
#      (scripts/ssh-lib.sh): no SSH port is open to the internet, no
#      permanent key anywhere, no secret in GitHub
#   3. for dw-a, dw-b, then edge: copy the release over SSH and run
#      `sudo pad-deploy <release>` there. One node at a time; a node that fails
#      rolls itself back and stops the deployment (the next nodes keep the
#      old release).
#   4. the CA certificate and the API token from edge (.pad/), then
#      scripts/smoke-cloud.sh against the public URL (HTTPS, bearer token)
#
# Needs: Go, ssh, the AWS CLI v2 with credentials (aws configure, or the OIDC
# role in CI), and `terraform apply` done once.
set -euo pipefail

LAB=$(cd "$(dirname "$0")/.." && pwd)
NODES=(dw-a dw-b edge)
# shellcheck source=ssh-lib.sh
. "$LAB/scripts/ssh-lib.sh"

REL=$("$LAB/scripts/build.sh" "${1:-}" | tail -n1 | xargs dirname | xargs basename)
ART=$LAB/dist/$REL/pad-linux-arm64.tar.gz

[[ -n $(describe edge InstanceId) ]] || { echo "no running edge instance: terraform apply (or scripts/power.sh on) first" >&2; exit 1; }
EDGE_DNS=$(describe edge PublicDnsName)
TMP=$SSH_TMP

echo "release $REL -> $PROJECT (edge $EDGE_DNS)"
# a new instance finishes its first boot (packages, Cassandra) before anything else
for node in db "${NODES[@]}"; do
	remote "$node" "cloud-init status --wait >/dev/null; echo '  $node: ready'"
done
cp "$ART" "$TMP/$REL.tar.gz"
cp "$ART.sha256" "$TMP/$REL.tar.gz.sha256"
for node in "${NODES[@]}"; do
	echo "== $node"
	copy "$node" "$TMP/$REL.tar.gz" "$TMP/$REL.tar.gz.sha256"
	if ! remote "$node" sudo pad-deploy "$REL"; then
		echo "deployment of $REL failed on $node (rolled back there); the other nodes were not changed" >&2
		exit 1
	fi
done

fetch_creds "$LAB/.pad"
"$LAB/scripts/smoke-cloud.sh" "https://$EDGE_DNS"
echo "release $REL deployed: https://$EDGE_DNS (token and CA: $LAB/.pad)"
