#!/bin/bash
# Makes the S/MIME samples of `tests/smime_policy.rs`, and only those: the
# files named `smime-policy-*` in this directory. Nothing `make.sh` makes
# is touched, so this can be run on its own.
#
# `make.sh` throws its certificate authority's key away, so these samples
# have an authority of their own (`smime-policy-ca.der`), made here, used
# once and thrown away with the temporary directory. Needs `openssl` (3.4
# or later) on the PATH.
#
# The ports in the certificate below are the ones the test listens on:
# 47614 for OCSP and 47615 for the revocation list. Change them in both
# places or not at all.
#
# Usage: ./make-smime-policy.sh
set -euo pipefail

out="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

openssl req -x509 -newkey rsa:2048 -noenc -keyout ca.key -out ca.pem -days 3650 \
    -subj '/O=Rimu Policy Test CA/CN=Rimu Policy Test Root' \
    -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null
openssl x509 -in ca.pem -outform DER -out "$out/smime-policy-ca.der"

# A certificate that says where to ask whether it was revoked: an OCSP
# responder and a revocation list, both on this machine. Nothing may ask.
openssl req -newkey rsa:2048 -noenc -keyout revocation.key -out revocation.csr \
    -subj '/CN=anna@petrova.example/emailAddress=anna@petrova.example' 2>/dev/null
{
    printf 'subjectAltName=email:anna@petrova.example\n'
    printf 'keyUsage=critical,digitalSignature\n'
    printf 'extendedKeyUsage=emailProtection\n'
    printf 'authorityInfoAccess=OCSP;URI:http://127.0.0.1:47614/ocsp\n'
    printf 'crlDistributionPoints=URI:http://127.0.0.1:47615/list.crl\n'
} > revocation.ext
openssl x509 -req -in revocation.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out revocation.pem \
    -extfile revocation.ext -days 3000 2>/dev/null

printf 'The contract is ready to sign.\nAnna\n' > body.txt
openssl smime -sign -text -crlfeol -in body.txt -signer revocation.pem -inkey revocation.key \
    -from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example -subject 'Signed with S/MIME' \
    -out "$out/smime-policy-revocation.eml"
