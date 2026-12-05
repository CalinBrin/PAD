#!/usr/bin/env bash
# creds.sh: fetches what a client needs to call the API in AWS, from the edge
# instance where it is generated (pad-secrets), into Laborator4/.pad/
# (ignored by Git):
#
#   .pad/ca.crt  the private certificate authority of the HTTPS certificate
#   .pad/token   the bearer token: Authorization: Bearer <token>
#
# Over SSH through EC2 Instance Connect: only an AWS identity with the rights
# gets them. smoke-cloud.sh, demo-cloud.sh, power.sh and mcp-server/register.sh
# use them. Run it again after the edge instance is replaced.
#
#   curl --cacert .pad/ca.crt -H "Authorization: Bearer $(cat .pad/token)" https://<edge>/employees/emp-j-001
set -euo pipefail
LAB=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=ssh-lib.sh
. "$LAB/scripts/ssh-lib.sh"
fetch_creds "$LAB/.pad"
echo "credentials in $LAB/.pad: ca.crt, token"
