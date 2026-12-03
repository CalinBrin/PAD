#!/usr/bin/env bash
# deploy.sh [release]: builds the current commit and installs it on the EC2
# instances. The same script is the CD step of GitHub Actions
# (.github/workflows/lab4.yml).
#
#   1. scripts/build.sh                 binaries + SHA-256
#   2. a new SSH key, valid for this run only; EC2 Instance Connect pushes its
#      public half to an instance for 60 s before each connection (no
#      permanent key anywhere, no secret in GitHub)
#   3. for dw-a, dw-b, then edge: copy the release over SSH (dw-a and dw-b
#      through edge, the only instance reachable from the internet) and run
#      `sudo pad-deploy <release>` there. One node at a time; a node that fails
#      rolls itself back and stops the deployment (the next nodes keep the
#      old release).
#   4. scripts/smoke-cloud.sh against the public URL
#
# Needs: Go, ssh, the AWS CLI with credentials (aws configure, or the OIDC
# role in CI), and `terraform apply` done once.
set -euo pipefail

LAB=$(cd "$(dirname "$0")/.." && pwd)
export AWS_REGION=${AWS_REGION:-eu-north-1} AWS_PAGER=""
PROJECT=${PROJECT:-pad-lab4}
NODES=(dw-a dw-b edge)

REL=$("$LAB/scripts/build.sh" "${1:-}" | tail -n1 | xargs dirname | xargs basename)
ART=$LAB/dist/$REL/pad-linux-arm64.tar.gz

# describe <node> <query>: one field of the running instance tagged Node=<node>
describe() {
	aws ec2 describe-instances \
		--filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=$1" "Name=instance-state-name,Values=running" \
		--query "Reservations[].Instances[].$2" --output text
}

EDGE_ID=$(describe edge InstanceId)
[[ -n $EDGE_ID ]] || { echo "no running edge instance: terraform apply first" >&2; exit 1; }
EDGE_IP=$(describe edge PublicIpAddress)
EDGE_DNS=$(describe edge PublicDnsName)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ssh-keygen -q -t ed25519 -N '' -C "pad-lab4-deploy" -f "$TMP/key"
SSH=(-i "$TMP/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15
	-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$TMP/known_hosts" -o LogLevel=ERROR)

# push <instance-id>: authorize the key on the instance for 60 seconds
push() {
	aws ec2-instance-connect send-ssh-public-key --instance-id "$1" --instance-os-user ec2-user \
		--ssh-public-key "file://$TMP/key.pub" --query Success --output text >/dev/null
}

# connect <node>: sets TARGET and JUMP (ssh options) for the node; pushes the key
connect() {
	local id
	id=$(describe "$1" InstanceId)
	[[ -n $id ]] || { echo "no running instance for $1: terraform apply first" >&2; exit 1; }
	push "$EDGE_ID"
	if [[ $1 == edge ]]; then
		TARGET=ec2-user@$EDGE_IP
		JUMP=()
	else
		push "$id"
		TARGET=ec2-user@$(describe "$1" PrivateIpAddress)
		JUMP=(-o "ProxyCommand=ssh ${SSH[*]} -W %h:%p ec2-user@$EDGE_IP")
	fi
}

# remote <node> <command>: runs a command on the node (retries while a new
# instance is still starting its SSH server)
remote() {
	local node=$1
	shift
	for attempt in 1 2 3 4 5 6 7 8 9 10; do
		connect "$node"
		if ssh "${SSH[@]}" "${JUMP[@]}" "$TARGET" true 2>/dev/null; then
			connect "$node"
			ssh "${SSH[@]}" "${JUMP[@]}" "$TARGET" "$@"
			return
		fi
		echo "  $node: SSH not ready yet (attempt $attempt)"
		sleep 10
	done
	echo "$node: no SSH connection" >&2
	return 1
}

copy() { # copy <node> <file>...
	local node=$1
	shift
	connect "$node"
	scp -q "${SSH[@]}" "${JUMP[@]}" "$@" "$TARGET:/opt/pad/incoming/"
}

echo "release $REL -> $PROJECT (edge $EDGE_IP)"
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

"$LAB/scripts/smoke-cloud.sh" "http://$EDGE_DNS"
echo "release $REL deployed: http://$EDGE_DNS"
