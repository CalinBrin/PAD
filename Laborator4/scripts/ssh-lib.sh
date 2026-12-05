# ssh-lib.sh, sourced by deploy.sh and creds.sh: SSH to the instances of the
# project with no SSH port open to the internet.
#
#   - a new key pair for this run only; EC2 Instance Connect pushes its public
#     half to an instance for 60 s before each connection (no permanent key)
#   - the connection is a tunnel opened by the AWS API through the EC2 Instance
#     Connect Endpoint of the VPC (aws ec2-instance-connect open-tunnel, as
#     ProxyCommand); the security groups accept port 22 from that endpoint only
#
# Both need AWS credentials with the rights (aws configure, or the OIDC role
# of the CD job: infra/terraform/iam.tf).

export AWS_REGION=${AWS_REGION:-eu-north-1} AWS_PAGER=""
PROJECT=${PROJECT:-pad-lab4}

# describe <node> <query>: one field of the running instance tagged Node=<node>
describe() {
	aws ec2 describe-instances \
		--filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Node,Values=$1" "Name=instance-state-name,Values=running" \
		--query "Reservations[].Instances[].$2" --output text
}

SSH_TMP=$(mktemp -d)
trap 'rm -rf "$SSH_TMP"' EXIT
ssh-keygen -q -t ed25519 -N '' -C "pad-lab4-deploy" -f "$SSH_TMP/key"
# the host name given to ssh is the instance id (%h): the tunnel opens to it
SSH=(-i "$SSH_TMP/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15
	-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$SSH_TMP/known_hosts" -o LogLevel=ERROR
	-o "ProxyCommand=aws ec2-instance-connect open-tunnel --instance-id %h")

# target <node>: pushes the key to the node for 60 s and sets TARGET
target() {
	local id
	id=$(describe "$1" InstanceId)
	[[ -n $id ]] || { echo "no running instance for $1 (scripts/power.sh on, or terraform apply)" >&2; exit 1; }
	aws ec2-instance-connect send-ssh-public-key --instance-id "$id" --instance-os-user ec2-user \
		--ssh-public-key "file://$SSH_TMP/key.pub" --query Success --output text >/dev/null
	TARGET=ec2-user@$id
}

# remote <node> <command>: runs a command on the node (retries while a new
# instance is still starting its SSH server)
remote() {
	local node=$1
	shift
	for attempt in 1 2 3 4 5 6 7 8 9 10; do
		target "$node"
		if ssh "${SSH[@]}" "$TARGET" true 2>/dev/null; then
			target "$node"
			ssh "${SSH[@]}" "$TARGET" "$@"
			return
		fi
		echo "  $node: SSH not ready yet (attempt $attempt)" >&2
		sleep 10
	done
	echo "$node: no SSH connection" >&2
	return 1
}

# copy <node> <file>...: copies files to /opt/pad/incoming/ on the node
copy() {
	local node=$1
	shift
	target "$node"
	scp -q "${SSH[@]}" "$@" "$TARGET:/opt/pad/incoming/"
}

# fetch_creds <dir>: the CA certificate and the API token from the edge
# instance (generated there by pad-secrets) -> <dir>/ca.crt, <dir>/token
fetch_creds() {
	local dir=$1
	mkdir -p "$dir" && chmod 700 "$dir"
	remote edge 'sudo cat /etc/pad/tls/ca.crt' >"$dir/ca.crt.new"
	(umask 077 && remote edge "sudo sed -n 's/^PROXY_TOKEN=//p' /etc/pad/security.env" >"$dir/token.new")
	grep -q 'BEGIN CERTIFICATE' "$dir/ca.crt.new" && [[ -s $dir/token.new ]] ||
		{ echo "edge has no token or certificate yet (pad-secrets did not run)" >&2; return 1; }
	mv "$dir/ca.crt.new" "$dir/ca.crt"
	mv "$dir/token.new" "$dir/token"
}
