#!/bin/bash
# Makes the certificates the tests of encrypting with S/MIME encrypt to,
# and only those: the files named `smime-recipient-*` in this directory.
# They have an authority of their own (`smime-recipient-ca.der`), whose key
# is thrown away with the temporary directory. The private keys that are
# kept (`*.key.der`, PKCS #8) are for opening the tests' own messages again
# and protect nothing. Needs `openssl` (3.4 or later) on the PATH.
#
# All are valid from 2026 to 2040 and name bo@studio.example.
# - `smime-recipient-rsa.der`, with key: RSA, and neither a key usage nor an
#   extended key usage, so it may do anything.
# - `smime-recipient-p256.der`, `-p384.der`, with keys: elliptic curve keys
#   for key agreement.
# - `smime-recipient-p521.der`: the same on a curve Rimu does not encrypt to.
# - `smime-recipient-p256-signs.der`: an elliptic curve key for signing.
# - `smime-recipient-any.der`: RSA, extended key usage "any".
# - `smime-recipient-web.der`: RSA, extended key usage serverAuth.
# - `smime-recipient-short.der`: an RSA key of 1024 bits.
# - `smime-recipient-chained.der`: RSA, issued by the authority in between,
#   `smime-recipient-intermediate.der`. It says where to fetch that
#   certificate and where to ask whether it was revoked, all on this
#   machine. Nothing may ask: the test listens on those ports, 47616 for the
#   issuer, 47617 for OCSP and 47618 for the revocation list. Change them in
#   both places or not at all.
#
# Usage: ./make-smime-recipients.sh
set -euo pipefail

out="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

dates=(-not_before 20260101000000Z -not_after 20400101000000Z)
openssl req -x509 -newkey rsa:2048 -noenc -keyout ca.key -out ca.pem "${dates[@]}" \
    -subj '/O=Rimu Recipient Test CA/CN=Rimu Recipient Test Root' \
    -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null
openssl x509 -in ca.pem -outform DER -out "$out/smime-recipient-ca.der"

openssl req -newkey rsa:2048 -noenc -keyout mid.key -out mid.csr \
    -subj '/O=Rimu Recipient Test CA/CN=Rimu Recipient Test Issuing' 2>/dev/null
printf 'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n' > mid.ext
openssl x509 -req -in mid.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out mid.pem -extfile mid.ext "${dates[@]}" 2>/dev/null
openssl x509 -in mid.pem -outform DER -out "$out/smime-recipient-intermediate.der"

# recipient <name> <issuer> <key algorithm> <extension>...
recipient() {
    local name="$1" issuer="$2" algorithm="$3"
    shift 3
    local options=()
    case "$algorithm" in
        rsa:*) options=(-newkey "$algorithm") ;;
        *) options=(-newkey ec -pkeyopt "ec_paramgen_curve:$algorithm") ;;
    esac
    openssl req "${options[@]}" -noenc -keyout "$name.key" -out "$name.csr" -subj "/CN=Bo Studio ($name)" 2>/dev/null
    printf '%s\n' 'subjectAltName=email:bo@studio.example' "$@" > "$name.ext"
    openssl x509 -req -in "$name.csr" -CA "$issuer.pem" -CAkey "$issuer.key" -CAcreateserial -out "$name.pem" \
        -extfile "$name.ext" "${dates[@]}" 2>/dev/null
    openssl x509 -in "$name.pem" -outform DER -out "$out/smime-recipient-$name.der"
}
# keep <name>: keep the private key of a certificate made above.
keep() {
    openssl pkcs8 -topk8 -nocrypt -in "$1.key" -outform DER -out "$out/smime-recipient-$1.key.der"
}

mail='extendedKeyUsage=emailProtection'
recipient rsa ca rsa:2048
recipient p256 ca P-256 'keyUsage=critical,keyAgreement' "$mail"
recipient p384 ca P-384 'keyUsage=critical,keyAgreement' "$mail"
recipient p521 ca P-521 'keyUsage=critical,keyAgreement' "$mail"
recipient p256-signs ca P-256 'keyUsage=critical,digitalSignature' "$mail"
recipient any ca rsa:2048 'keyUsage=critical,keyEncipherment' 'extendedKeyUsage=anyExtendedKeyUsage'
recipient web ca rsa:2048 'keyUsage=critical,keyEncipherment' 'extendedKeyUsage=serverAuth'
recipient short ca rsa:1024 'keyUsage=critical,keyEncipherment' "$mail"
recipient chained mid rsa:2048 'keyUsage=critical,keyEncipherment' "$mail" \
    'authorityInfoAccess=caIssuers;URI:http://127.0.0.1:47616/issuing.der,OCSP;URI:http://127.0.0.1:47617/ocsp' \
    'crlDistributionPoints=URI:http://127.0.0.1:47618/list.crl'
keep rsa
keep p256
keep p384
echo "made smime-recipient-* in $out"
