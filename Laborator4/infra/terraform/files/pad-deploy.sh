#!/bin/bash
# pad-deploy <release>: installs a release (a Git commit) on this instance.
#
# scripts/deploy.sh (or the CD job) copies the release over SSH to
#   /opt/pad/incoming/<release>.tar.gz (+ .sha256)
# and runs `sudo pad-deploy <release>`. Steps:
#   1. check the SHA-256 and unpack the release (once: a release already
#      present is reused);
#   2. point /opt/pad/current at it and install the systemd unit and the
#      deploy script the release brings (deploy/);
#   3. dw-a only: create or update the Cassandra schema (idempotent);
#   4. restart the services of this node ONE AT A TIME, each only after the
#      previous one is up again with the new build (the proxy keeps serving
#      from the other replicas while one restarts);
#   5. a service that does not come up -> every service goes back to the
#      previous release and the command fails (exit 1), which stops the
#      deployment of the other nodes.
set -euo pipefail

REL=${1:?usage: pad-deploy <release>}
[[ $REL =~ ^[0-9a-zA-Z._-]+$ ]] || { echo "invalid release name: $REL" >&2; exit 2; }
# shellcheck disable=SC1091
source /etc/pad/node.env # PAD_NODE, PAD_SERVICES, PAD_MIGRATE

ROOT=/opt/pad
DIR=$ROOT/releases/$REL
IN=$ROOT/incoming/$REL.tar.gz
WAIT=${PAD_WAIT:-90} # seconds a service has to come up

log() { echo "$(date -u +%FT%TZ) [$PAD_NODE] $*"; }

# value of KEY in /etc/pad/<service>.env (not sourced: values have spaces)
envval() { sed -n "s/^$2=//p" "/etc/pad/$1.env" | head -n1; }

# up <service> <release>: the service answers on its health URL (and reports
# the expected build), or at least stays running when it has no HTTP port
up() {
	local svc=$1 rel=$2 url versioned body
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

# 1. verify and unpack
if [[ ! -d $DIR/bin ]]; then
	[[ -f $IN && -f $IN.sha256 ]] || { log "$IN not found: copy the release first (scripts/deploy.sh)"; exit 1; }
	want=$(cut -d' ' -f1 "$IN.sha256")
	got=$(sha256sum "$IN" | cut -d' ' -f1)
	[[ $want == "$got" ]] || { log "checksum mismatch for $IN"; exit 1; }
	rm -rf "$DIR.partial" && mkdir -p "$DIR.partial"
	tar -xzf "$IN" -C "$DIR.partial"
	chmod -R a+rX "$DIR.partial"
	mv -T "$DIR.partial" "$DIR"
	log "release $REL unpacked"
fi
rm -f "$IN" "$IN.sha256"

# 2. switch; the release brings its own systemd unit and the next version of
# this script (changes reach the instances with a deployment, without
# recreating them)
PREV=$(cat $ROOT/RELEASE 2>/dev/null || true)
ln -sfn "$DIR" $ROOT/current.new && mv -T $ROOT/current.new $ROOT/current
if [[ -d $DIR/deploy ]]; then
	install -m 0644 "$DIR/deploy/pad@.service" /etc/systemd/system/pad@.service
	install -m 0755 "$DIR/deploy/pad-deploy.sh" /usr/local/bin/pad-deploy
	# edge (the node of the proxy): token and HTTPS certificate
	if [[ " $PAD_SERVICES " == *" proxy "* && -f $DIR/deploy/pad-secrets.sh ]]; then
		install -m 0755 "$DIR/deploy/pad-secrets.sh" /usr/local/bin/pad-secrets
		install -m 0644 "$DIR/deploy/pad-secrets.service" /etc/systemd/system/pad-secrets.service
	fi
	systemctl daemon-reload
fi
if [[ -f /etc/systemd/system/pad-secrets.service ]]; then
	systemctl enable --quiet pad-secrets
	systemctl restart pad-secrets # keeps the token and the CA, issues the certificate again
fi

# 3. schema (waits for Cassandra, at most 5 minutes)
if [[ -n ${PAD_MIGRATE:-} ]]; then
	log "creating / updating the Cassandra schema"
	(
		set -a
		# shellcheck disable=SC1090
		source <(grep -E '^(CASSANDRA_[A-Z_]+|LOG_FORMAT)=' "/etc/pad/$PAD_MIGRATE.env")
		exec runuser -u pad -- "$ROOT/current/bin/datawarehouse" -migrate
	) || { log "schema migration failed"; exit 1; }
fi

# 4. rolling restart, 5. rollback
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
