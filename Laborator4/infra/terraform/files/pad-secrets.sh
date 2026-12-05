#!/bin/bash
# pad-secrets: the secrets of the public entry point, generated on the edge
# instance itself (they never go through Terraform, its state or Git). Runs at
# every boot (pad-secrets.service), before the services:
#
#   /etc/pad/security.env          PROXY_TOKEN, the bearer token of the API (once)
#   /etc/pad/tls/ca.crt, ca.key    a private certificate authority (once)
#   /etc/pad/tls/server.crt, .key  the HTTPS certificate of the proxy, signed by
#                                  that CA, issued again at every boot for the
#                                  current public name and address (both
#                                  change at every start of the instance)
#
# A client trusts ca.crt and sends the token; scripts/creds.sh fetches both
# over SSH (EC2 Instance Connect). New token: delete security.env, then
# `systemctl restart pad-secrets 'pad@*'`.
# Shipped in every release (deploy/) and installed by pad-deploy on edge.
set -euo pipefail
umask 077
D=/etc/pad/tls
mkdir -p "$D"
chmod 0755 "$D"

# the public name and address of this instance (IMDSv2)
md=$(curl -fsS -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)
imds() { curl -fsS -H "X-aws-ec2-metadata-token: $md" "http://169.254.169.254/latest/meta-data/$1" 2>/dev/null || true; }
dns=$(imds public-hostname)
ip=$(imds public-ipv4)

if [[ ! -s /etc/pad/security.env ]]; then
	echo "PROXY_TOKEN=$(openssl rand -hex 32)" >/etc/pad/security.env.new
	mv /etc/pad/security.env.new /etc/pad/security.env
	echo "new API token generated"
fi

if [[ ! -s $D/ca.key ]]; then
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 \
		-keyout "$D/ca.key" -out "$D/ca.crt" -subj "/CN=PAD Lab 4 private CA" \
		-addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
	echo "new certificate authority generated"
fi

san="DNS:localhost,IP:127.0.0.1"
[[ -n $dns ]] && san="DNS:$dns,$san"
[[ -n $ip ]] && san="$san,IP:$ip"
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
	-keyout "$D/server.key.new" -out "$D/server.csr" -subj "/CN=${dns:-localhost}" 2>/dev/null
openssl x509 -req -in "$D/server.csr" -CA "$D/ca.crt" -CAkey "$D/ca.key" -days 90 \
	-set_serial "0x$(openssl rand -hex 16)" -out "$D/server.crt.new" -extfile <(printf '%s\n' \
		"subjectAltName=$san" "basicConstraints=critical,CA:FALSE" \
		"keyUsage=critical,digitalSignature" "extendedKeyUsage=serverAuth") 2>/dev/null
mv "$D/server.key.new" "$D/server.key"
mv "$D/server.crt.new" "$D/server.crt"
rm -f "$D/server.csr"

# the services run as the user pad: they read the token and the server key
chown root:pad /etc/pad/security.env "$D/server.key"
chmod 0640 /etc/pad/security.env "$D/server.key"
chmod 0644 "$D/ca.crt" "$D/server.crt"
chmod 0600 "$D/ca.key"
echo "HTTPS certificate issued for $san"
