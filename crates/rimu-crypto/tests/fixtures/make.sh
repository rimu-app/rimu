#!/bin/bash
# Makes the signed sample messages in this directory.
#
# Every key is made here, used once and thrown away with the temporary
# directory: no private key is kept, so the samples cannot be extended
# without running this again (which replaces all of them). Needs `gpg`
# (GnuPG 2.4 or later) and `openssl` (3.4 or later) on the PATH.
#
# Usage: ./make.sh
set -euo pipefail

out="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

# Write text with CRLF line ends, as mail has on the wire.
crlf() { sed -e 's/$/\r/'; }

# ---------------------------------------------------------------- OpenPGP
export GNUPGHOME="$work/gnupg"
mkdir -m 700 "$GNUPGHOME"

# Make a key without a passphrase and export its public half.
# $1: user id, $2: algorithm, $3: file name for the public key.
pgp_key() {
    gpg --batch --quiet --passphrase '' --quick-generate-key "$1" "$2" sign never
    gpg --batch --export "$1" > "$out/$3"
}
pgp_key 'Anna Petrova <anna@petrova.example>' ed25519 pgp-anna.key
pgp_key 'Billing <billing@petrova.example>' rsa3072 pgp-billing.key
# A key that expired in June 2020; its sample message was signed in March 2020, while it was good.
gpg --batch --quiet --passphrase '' --faked-system-time 20200101T000000 \
    --quick-generate-key 'Old Anna <old@petrova.example>' ed25519 sign 2020-06-01
gpg --batch --export old@petrova.example > "$out/pgp-expired.key"

# Make a PGP/MIME message.
# $1: signer's address, $2: From line, $3: file name, $4: an Autocrypt
# header field to add (may be empty), $5: extra gpg options (may be empty).
pgp_message() {
    printf 'Content-Type: text/plain; charset=utf-8\n\nThe invoice is attached to the next mail.\nAnna\n' | crlf > part
    # shellcheck disable=SC2086
    gpg --batch --yes --quiet --passphrase '' --pinentry-mode loopback $5 \
        --local-user "$1" --armor --detach-sign --output sig.asc part
    {
        printf 'From: %s\nTo: reader@rimu.example\nSubject: Signed with PGP\n' "$2"
        printf 'Date: Thu, 17 Dec 2026 10:00:00 +0000\nMessage-ID: <%s@petrova.example>\n' "$3"
        if [ -n "$4" ]; then printf '%s\n' "$4"; fi
        printf 'MIME-Version: 1.0\nContent-Type: multipart/signed; micalg=pgp-sha512;\n'
        printf ' protocol="application/pgp-signature"; boundary="sig-b"\n\n--sig-b\n'
    } | crlf > "$out/$3"
    cat part >> "$out/$3"
    {
        printf '\n--sig-b\nContent-Type: application/pgp-signature; name="signature.asc"\n'
        printf 'Content-Disposition: attachment; filename="signature.asc"\n\n'
        cat sig.asc
        printf '\n--sig-b--\n'
    } | crlf >> "$out/$3"
}
autocrypt="Autocrypt: addr=anna@petrova.example; prefer-encrypt=mutual; keydata=$(base64 < "$out/pgp-anna.key" | tr -d '\n')"
pgp_message anna@petrova.example 'Anna Petrova <anna@petrova.example>' pgp-signed.eml '' ''
pgp_message anna@petrova.example 'Anna Petrova <anna@petrova.example>' pgp-autocrypt.eml "$autocrypt" ''
pgp_message billing@petrova.example 'Anna Petrova <anna@petrova.example>' pgp-other-address.eml '' ''
pgp_message old@petrova.example 'Old Anna <old@petrova.example>' pgp-expired-key.eml '' '--faked-system-time 20200301T000000'

# ----------------------------------------------------------------- S/MIME
openssl req -x509 -newkey rsa:2048 -noenc -keyout ca.key -out ca.pem -days 3650 \
    -subj '/O=Petrova Studio CA/CN=Petrova Studio Test Root' \
    -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null
openssl x509 -in ca.pem -outform DER -out "$out/smime-ca.der"

# Issue a certificate for one address.
# $1: address, $2: base file name, $3: extra `openssl x509` options.
smime_cert() {
    openssl req -newkey rsa:2048 -noenc -keyout "$2.key" -out "$2.csr" -subj "/CN=$1/emailAddress=$1" 2>/dev/null
    printf 'subjectAltName=email:%s\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=emailProtection\n' "$1" > "$2.ext"
    # shellcheck disable=SC2086
    openssl x509 -req -in "$2.csr" -CA ca.pem -CAkey ca.key -CAcreateserial -out "$2.pem" -extfile "$2.ext" $3 2>/dev/null
}
smime_cert anna@petrova.example anna '-days 3000'
smime_cert billing@petrova.example billing '-days 3000'
smime_cert anna@petrova.example expired '-not_before 20200101000000Z -not_after 20210101000000Z'
# A certificate for web servers only, with Anna's address in it.
openssl req -newkey rsa:2048 -noenc -keyout web.key -out web.csr -subj '/CN=anna@petrova.example' 2>/dev/null
printf 'subjectAltName=email:anna@petrova.example\nextendedKeyUsage=serverAuth\n' > web.ext
openssl x509 -req -in web.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out web.pem -extfile web.ext -days 3000 2>/dev/null

printf 'The contract is ready to sign.\nAnna\n' > body.txt

# Make an S/MIME message.
# $1: certificate base name, $2: file name, $3: extra `openssl smime` options.
smime_message() {
    # shellcheck disable=SC2086
    openssl smime -sign -text -crlfeol -in body.txt -signer "$1.pem" -inkey "$1.key" $3 \
        -from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example -subject 'Signed with S/MIME' \
        -out "$out/$2"
}
smime_message anna smime-signed.eml ''
smime_message anna smime-opaque.eml '-nodetach'
smime_message billing smime-other-address.eml ''
smime_message expired smime-expired.eml ''
smime_message web smime-web-certificate.eml ''
