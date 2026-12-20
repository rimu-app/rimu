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
# - `smime-signer-utf8.der`: may sign mail, to 2040; its one address,
#   rémi@rimu.example, stands in an `SmtpUTF8Mailbox` other name (RFC 8398).
#
# It also makes `smime-unreadable-names.p12` (passphrase `rimu`): an
# identity whose certificate has its one address in a subject alternative
# name extension that cannot be decoded (the tag of the list of names is
# changed after signing, so the certificate still parses and its names do
# not). The test imports it into a keychain of its own.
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
# The certificate with an internationalized address.
# The extension is given as DER, since openssl's own syntax for an other
# name does not take UTF-8 from the command line: a list of names with one
# [0] other name, id-on-SmtpUTF8Mailbox, holding the UTF8String
# "rémi@rimu.example".
openssl req -x509 -newkey rsa:2048 -noenc -keyout utf8.key -out utf8.pem \
    -not_before 20260101000000Z -not_after 20400101000000Z \
    -subj "/O=Rimu Signer Test/CN=Remi" \
    -addext 'subjectAltName=DER:3022a02006082b06010505070809a0140c1272c3a96d694072696d752e6578616d706c65' \
    -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=emailProtection' 2>/dev/null
openssl x509 -in utf8.pem -outform DER -out "$out/smime-signer-utf8.der"

# Two more of the same kind, for comparing mailboxes: one address with
# its domain as A-labels, and the same with a capital in the local part,
# which is another mailbox.
#   smime-signer-idn.der:       rémi@xn--bcher-kva.example
#   smime-signer-idn-upper.der: Rémi@xn--bcher-kva.example
idn() {
    local name="$1" names="$2"
    openssl req -x509 -newkey rsa:2048 -noenc -keyout "$name.key" -out "$name.pem" \
        -not_before 20260101000000Z -not_after 20400101000000Z \
        -subj "/O=Rimu Signer Test/CN=$name" -addext "subjectAltName=DER:$names" \
        -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=emailProtection' 2>/dev/null
    openssl x509 -in "$name.pem" -outform DER -out "$out/smime-signer-$name.der"
}
idn idn 302ba02906082b06010505070809a01d0c1b72c3a96d6940786e2d2d62636865722d6b76612e6578616d706c65
idn idn-upper 302ba02906082b06010505070809a01d0c1b52c3a96d6940786e2d2d62636865722d6b76612e6578616d706c65

# The identity with names nobody can decode.
openssl req -x509 -newkey rsa:2048 -noenc -keyout unreadable.key -out unreadable.pem \
    -not_before 20260101000000Z -not_after 20400101000000Z \
    -subj "/O=Rimu Signer Test/CN=Unreadable names" \
    -addext 'subjectAltName=email:hidden@rimu.example' \
    -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=emailProtection' 2>/dev/null
openssl x509 -in unreadable.pem -outform DER -out unreadable.der
python3 - <<'PY'
data = bytearray(open("unreadable.der", "rb").read())
# The extension's OID (2.5.29.17), then the OCTET STRING that holds the names.
oid = bytes([0x06, 0x03, 0x55, 0x1D, 0x11, 0x04])
at = data.index(oid) + len(oid)
assert data[at + 1] == 0x30
data[at + 1] = 0x31
open("damaged.der", "wb").write(data)
PY
# openssl reports the certificate as invalid here and still converts it.
openssl x509 -inform DER -in damaged.der -out damaged.pem 2>/dev/null || true
openssl pkcs12 -export -legacy -in damaged.pem -inkey unreadable.key -name 'Rimu test unreadable names' \
    -passout pass:rimu -out "$out/smime-unreadable-names.p12"
echo "made smime-signer-*.der and smime-unreadable-names.p12 in $out"
