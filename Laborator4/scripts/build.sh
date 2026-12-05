#!/usr/bin/env bash
# build.sh [release]: builds the release binaries for the EC2 instances
# (linux/arm64, Graviton) and packs them:
#
#   dist/<release>/pad-linux-arm64.tar.gz          bin/{proxy,datawarehouse,source-node,ingest,broker,client,loadgen},
#                                                  deploy/{pad@.service,pad-deploy.sh,pad-secrets.*}
#   dist/<release>/pad-linux-arm64.tar.gz.sha256
#
# release: the Git commit (12 characters) by default, with "-dirty" when the
# working tree has uncommitted changes. Every binary reports it on
# GET /version. Needs Go; the broker is built from ../Laborator1.
set -euo pipefail

LAB=$(cd "$(dirname "$0")/.." && pwd)
LAB1=$(cd "$LAB/../Laborator1" && pwd)

REL=${1:-}
if [[ -z $REL ]]; then
	REL=$(git -C "$LAB" rev-parse --short=12 HEAD)
	[[ -z $(git -C "$LAB" status --porcelain) ]] || REL="$REL-dirty"
fi

OUT=$LAB/dist/$REL
STAGE=$OUT/stage
rm -rf "$OUT" && mkdir -p "$STAGE/bin"

export CGO_ENABLED=0 GOOS=linux GOARCH=arm64
flags=(-trimpath -ldflags "-s -w -X pad-lab4/src/common/logx.Version=$REL")

echo "building release $REL (linux/arm64)"
(cd "$LAB" &&
	go build "${flags[@]}" -o "$STAGE/bin/proxy" ./src/proxy &&
	go build "${flags[@]}" -o "$STAGE/bin/datawarehouse" ./src/datawarehouse &&
	go build "${flags[@]}" -o "$STAGE/bin/source-node" ./src/source-node &&
	go build "${flags[@]}" -o "$STAGE/bin/ingest" ./src/ingest &&
	go build "${flags[@]}" -o "$STAGE/bin/client" ./src/client &&
	go build "${flags[@]}" -o "$STAGE/bin/loadgen" ./src/loadgen)
(cd "$LAB1" && go build -trimpath -ldflags "-s -w" -o "$STAGE/bin/broker" ./src/integration-service)
echo "$REL" >"$STAGE/RELEASE"
# the systemd unit and the deploy script travel with the release (pad-deploy installs them)
mkdir -p "$STAGE/deploy"
cp "$LAB/infra/terraform/files/pad@.service" "$LAB/infra/terraform/files/pad-deploy.sh" \
	"$LAB/infra/terraform/files/pad-secrets.sh" "$LAB/infra/terraform/files/pad-secrets.service" "$STAGE/deploy/"

ART=pad-linux-arm64.tar.gz
# no macOS extended attributes in the archive (GNU tar on Linux would warn)
xattrs=()
tar --no-xattrs -cf /dev/null -T /dev/null 2>/dev/null && xattrs=(--no-xattrs)
COPYFILE_DISABLE=1 tar "${xattrs[@]}" -czf "$OUT/$ART" -C "$STAGE" bin deploy RELEASE
(cd "$OUT" && if command -v sha256sum >/dev/null; then sha256sum "$ART"; else shasum -a 256 "$ART"; fi) >"$OUT/$ART.sha256"
rm -rf "$STAGE"
echo "$OUT/$ART"
