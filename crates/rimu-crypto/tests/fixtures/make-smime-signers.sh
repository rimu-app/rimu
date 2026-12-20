#!/bin/bash
# Makes the certificates the tests of choosing a certificate for signing
# outgoing mail read, and only those: the files named `smime-signer-*` in
# this directory. Each is self-signed and names signer@rimu.example; the
# private keys are thrown away with the temporary directory, because the
# tests only read what the certificates say. Needs `openssl` (3.4 or
# later) on the PATH.
#
# - `smime-signer-ok.der`: may sign mail, valid 2026 to 2029.
# - `smime-signer-future.der`: may sign mail, valid 2030 to 2040.
# - `smime-signer-encrypt-only.der`: key usage keyEncipherment, to 2040.
# - `smime-signer-web.der`: extended key usage serverAuth, to 2040.
# - `smime-signer-expired.der`: may sign mail, valid 2020 to 2021.
#
# Usage: ./make-smime-signers.sh
set -euo pipefail

out="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

# make <name> <not before> <not after> <extension>...
make() {
    local name="$1" from="$2" to="$3"
    shift 3
    local extensions=(-addext 'subjectAltName=email:signer@rimu.example')
    for extension in "$@"; do
        extensions+=(-addext "$extension")
    done
    openssl req -x509 -newkey rsa:2048 -noenc -keyout "$name.key" -out "$name.pem" \
        -not_before "$from" -not_after "$to" \
        -subj "/O=Rimu Signer Test/CN=signer@rimu.example ($name)" "${extensions[@]}" 2>/dev/null
    openssl x509 -in "$name.pem" -outform DER -out "$out/smime-signer-$name.der"
}

mail=('keyUsage=critical,digitalSignature' 'extendedKeyUsage=emailProtection')
make ok 20260101000000Z 20290101000000Z "${mail[@]}"
make future 20300101000000Z 20400101000000Z "${mail[@]}"
make encrypt-only 20260101000000Z 20400101000000Z 'keyUsage=critical,keyEncipherment' 'extendedKeyUsage=emailProtection'
make web 20260101000000Z 20400101000000Z 'keyUsage=critical,digitalSignature' 'extendedKeyUsage=serverAuth'
make expired 20200101000000Z 20210101000000Z "${mail[@]}"
echo "made smime-signer-*.der in $out"
