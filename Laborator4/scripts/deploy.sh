#!/usr/bin/env bash
# deploy.sh [release]: builds the current commit and installs it in AWS.
# The same script is the CD step of GitHub Actions (.github/workflows/lab4.yml).
#
#   1. scripts/build.sh                       binaries + SHA-256
#   2. upload to s3://pad-lab4-artifacts-<account>/releases/<release>/
#   3. pad-deploy <release> on dw-a, then dw-b, then edge, through AWS Systems
#      Manager (no SSH). One node at a time; a node that fails rolls itself
#      back and stops the deployment (the next nodes keep the old release).
#   4. releases/current = <release> (an instance created later installs it)
#   5. scripts/smoke-cloud.sh against the public URL
#
# Needs: Go, the AWS CLI with credentials (aws configure, or the OIDC role in
# CI), and `terraform apply` done once. Region: AWS_REGION (eu-central-1).
set -euo pipefail

LAB=$(cd "$(dirname "$0")/.." && pwd)
export AWS_REGION=${AWS_REGION:-eu-central-1} AWS_PAGER=""
PROJECT=${PROJECT:-pad-lab4}
NODES=(dw-a dw-b edge)

REL=$("$LAB/scripts/build.sh" "${1:-}" | tail -n1 | xargs dirname | xargs basename)
ART=$LAB/dist/$REL/pad-linux-arm64.tar.gz

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=$PROJECT-artifacts-$ACCOUNT
echo "release $REL -> s3://$BUCKET/releases/$REL/"
aws s3 cp --only-show-errors "$ART" "s3://$BUCKET/releases/$REL/"
aws s3 cp --only-show-errors "$ART.sha256" "s3://$BUCKET/releases/$REL/"

instance() {
	aws ec2 describe-instances \
		--filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=$1" "Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].InstanceId' --output text
}

# run <instance> <command>: Run Command and wait; prints the output
run() {
	local id cmd status
	id=$1
	cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
		--comment "pad-lab4 deploy $REL" --timeout-seconds 600 \
		--parameters "commands=[\"$2\"]" --query Command.CommandId --output text)
	while :; do
		sleep 3
		status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
			--query Status --output text 2>/dev/null || echo Pending)
		case $status in
		Pending | InProgress | Delayed) ;;
		*) break ;;
		esac
	done
	aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
		--query '[StandardOutputContent,StandardErrorContent]' --output text
	[[ $status == Success ]]
}

for node in "${NODES[@]}"; do
	id=$(instance "$node")
	[[ -n $id ]] || { echo "no running instance for $node: terraform apply first" >&2; exit 1; }
	echo "== $node ($id)"
	if ! run "$id" "pad-deploy $REL"; then
		echo "deployment of $REL failed on $node (rolled back there); the other nodes were not changed" >&2
		exit 1
	fi
done

printf '%s' "$REL" | aws s3 cp --only-show-errors - "s3://$BUCKET/releases/current"

DNS=$(aws ec2 describe-instances --instance-ids "$(instance edge)" \
	--query 'Reservations[].Instances[].PublicDnsName' --output text)
"$LAB/scripts/smoke-cloud.sh" "http://$DNS"
echo "release $REL deployed: http://$DNS"
