#!/bin/bash
# pad-deploy <release>: installs a release (a Git commit) on this instance.
#
# Run by the CD job and by scripts/deploy.sh through AWS Systems Manager, and
# by cloud-init at the first boot. Steps:
#   1. download s3://$PAD_BUCKET/releases/<release>/pad-linux-arm64.tar.gz and
#      check its SHA-256 (once: a release already present is reused);
#   2. point /opt/pad/current at it;
#   3. restart the services of this node ONE AT A TIME, each only after the
#      previous one is up again (the proxy keeps serving from the other
#      replicas while one restarts);
#   4. a service that does not come up with the new build -> every service
#      goes back to the previous release and the command fails (exit 1),
#      which stops the deployment of the other nodes.
set -euo pipefail

REL=${1:?usage: pad-deploy <release>}
[[ $REL =~ ^[0-9a-zA-Z._-]+$ ]] || { echo "invalid release name: $REL" >&2; exit 2; }
# shellcheck disable=SC1091
source /etc/pad/node.env # PAD_NODE, PAD_BUCKET, PAD_SERVICES, AWS_REGION
export AWS_REGION

ROOT=/opt/pad
DIR=$ROOT/releases/$REL
ART=pad-linux-arm64.tar.gz
WAIT=${PAD_WAIT:-60} # seconds a service has to come up

log() { echo "$(date -u +%FT%TZ) [$PAD_NODE] $*"; }

# value of KEY in /etc/pad/<service>.env (not sourced: values have spaces)
envval() { sed -n "s/^$2=//p" "/etc/pad/$1.env" | head -n1; }

# up <service> <release>: the service answers on its health URL (and reports
# the expected build), or at least stays running when it has no HTTP port
up() {
	local svc=$1 rel=$2 url versioned
	url=$(envval "$svc" PAD_HEALTH)
	versioned=$(envval "$svc" PAD_VERSIONED)
	for _ in $(seq "$WAIT"); do
		sleep 1
		systemctl is-active --quiet "pad@$svc" || continue
		if [[ -z $url ]]; then
			sleep 2 # no HTTP port: running and not restarting
			systemctl is-active --quiet "pad@$svc" && return 0
			continue
		fi
		body=$(curl -fsS --max-time 2 "$url" 2>/dev/null) || continue
		if [[ $versioned != true ]] || grep -q "\"version\":\"$rel\"" <<<"$body"; then
			return 0
		fi
	done
	return 1
}

restart_all() {
	local rel=$1 svc
	for svc in $PAD_SERVICES; do
		systemctl enable --quiet "pad@$svc"
		systemctl restart "pad@$svc"
		if ! up "$svc" "$rel"; then
			log "pad@$svc is not up with release $rel after ${WAIT}s"
			journalctl -u "pad@$svc" -n 20 --no-pager || true
			return 1
		fi
		log "pad@$svc up (release $rel)"
	done
}

# 1. download and verify
if [[ ! -d $DIR/bin ]]; then
	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT
	log "downloading release $REL"
	aws s3 cp --only-show-errors "s3://$PAD_BUCKET/releases/$REL/$ART" "$tmp/$ART"
	aws s3 cp --only-show-errors "s3://$PAD_BUCKET/releases/$REL/$ART.sha256" "$tmp/$ART.sha256"
	(cd "$tmp" && sha256sum --check --status "$ART.sha256") || { log "checksum mismatch"; exit 1; }
	rm -rf "$DIR.partial" && mkdir -p "$DIR.partial"
	tar -xzf "$tmp/$ART" -C "$DIR.partial"
	chmod -R a+rX "$DIR.partial"
	mv -T "$DIR.partial" "$DIR"
fi

# 2. switch
PREV=$(cat $ROOT/RELEASE 2>/dev/null || true)
ln -sfn "$DIR" $ROOT/current.new && mv -T $ROOT/current.new $ROOT/current

# 3. rolling restart, 4. rollback
if restart_all "$REL"; then
	echo "$REL" >$ROOT/RELEASE
	# keep the last 3 releases
	ls -1dt $ROOT/releases/*/ 2>/dev/null | tail -n +4 | xargs -r rm -rf
	log "release $REL deployed"
	exit 0
fi
if [[ -n $PREV && $PREV != "$REL" && -d $ROOT/releases/$PREV ]]; then
	log "rolling back to $PREV"
	ln -sfn "$ROOT/releases/$PREV" $ROOT/current.new && mv -T $ROOT/current.new $ROOT/current
	restart_all "$PREV" || log "rollback to $PREV failed too"
fi
exit 1
