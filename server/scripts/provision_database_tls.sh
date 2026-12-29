#!/bin/sh
# Runs once per Compose project with separate volumes for each database and the public CA.
set -eu
umask 077
cd /certs

if [ "${1:-}" != --rotate ] && [ -f public/ca.crt ]; then
    for host in database powersync-storage; do
        test -s "$host/server.key"
        openssl verify -purpose sslserver -verify_hostname "$host" -CAfile public/ca.crt "$host/server.crt"
        if ! openssl x509 -in "$host/server.crt" -noout -checkend 2592000; then
            echo "Rotate database TLS certificates within 30 days. See the deployment guide." >&2
        fi
    done
    exit 0
fi

# The signing key only exists on tmpfs while issuing this pair of certificates.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
    -subj '/CN=Papyrus database CA' -days 3651 -keyout "$work/ca.key" -out "$work/ca.crt" \
    -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' -addext 'keyUsage=critical,keyCertSign'

for host in database powersync-storage; do
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
        -subj "/CN=$host" -keyout "$work/$host.key" -out "$work/$host.csr"
    printf 'subjectAltName=DNS:%s\nbasicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth\n' "$host" > "$work/extensions"
    openssl x509 -req -in "$work/$host.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" \
        -extfile "$work/extensions" -days 1095 -out "$work/$host.crt"
    # The postgres user in postgres:17-alpine has uid 70.
    install -o 70 -m 600 "$work/$host.key" "$host/server.key"
    install -m 644 "$work/$host.crt" "$host/server.crt"
done
install -m 644 "$work/ca.crt" public/ca.crt
