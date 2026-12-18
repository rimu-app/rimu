#!/bin/bash
# Makes the signed sample messages in this directory.
#
# Every sender's key is made here, used once and thrown away with the
# temporary directory, so the samples cannot be extended without running
# this again (which replaces all of them). The private keys of the reader
# (`reader@rimu.example`, `locked@rimu.example`) are kept in this directory
# on purpose: the encrypted samples are written to them, and the tests open
# those samples. They protect nothing. Needs `gpg`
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

# A key that names two addresses. Only the first one ever announces it.
gpg --batch --quiet --passphrase '' --quick-generate-key 'Team <team@petrova.example>' ed25519 sign never
gpg --batch --quiet --passphrase '' --pinentry-mode loopback \
    --quick-add-uid team@petrova.example 'Mira Chen <mira@petrova.example>'
gpg --batch --export team@petrova.example > "$out/pgp-two-addresses.key"
pgp_message team@petrova.example 'Mira Chen <mira@petrova.example>' pgp-two-addresses.eml '' ''
# The revocation of that key, for a test that sticks it onto another key.
printf 'y\n0\n\ny\n' | gpg --quiet --no-tty --command-fd 0 --pinentry-mode loopback --passphrase '' \
    --output team-revocation.asc --gen-revoke team@petrova.example 2>/dev/null
gpg --batch --dearmor < team-revocation.asc > "$out/pgp-foreign-revocation.sig"

# Signatures a careful reader does not accept: made with SHA-1, and one
# that itself ran out the day after it was made.
pgp_message billing@petrova.example 'Billing <billing@petrova.example>' pgp-sha1.eml '' '--digest-algo SHA1'
pgp_message old@petrova.example 'Old Anna <old@petrova.example>' pgp-expired-signature.eml '' \
    '--faked-system-time 20200301T000000 --default-sig-expire 1d'

# A key that changes: it signs with a subkey, gets a second subkey, and
# then has the first one revoked. One export and one message per stage.
gpg --batch --quiet --passphrase '' --quick-generate-key 'Ivan Orlov <ivan@petrova.example>' ed25519 cert never
ivan="$(gpg --batch --with-colons --list-keys ivan@petrova.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --quick-add-key "$ivan" ed25519 sign never
gpg --batch --export ivan@petrova.example > "$out/pgp-ivan.key"
pgp_message ivan@petrova.example 'Ivan Orlov <ivan@petrova.example>' pgp-ivan.eml '' ''
sleep 2
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --quick-add-key "$ivan" ed25519 sign never
gpg --batch --export ivan@petrova.example > "$out/pgp-ivan-second-subkey.key"
second="$(gpg --batch --with-colons --list-keys ivan@petrova.example | awk -F: '/^fpr/ { last = $10 } END { print last }')"
pgp_message "$second!" 'Ivan Orlov <ivan@petrova.example>' pgp-ivan-second-subkey.eml '' ''
sleep 2
printf 'key 1\nrevkey\ny\n0\n\ny\nsave\n' | gpg --quiet --no-tty --command-fd 0 --pinentry-mode loopback \
    --passphrase '' --edit-key "$ivan" >/dev/null 2>&1
gpg --batch --export ivan@petrova.example > "$out/pgp-ivan-revoked.key"

# A key whose subkey may sign only until 2025: made in January 2024 for
# signing, limited to signing in to servers a year later. Its two exports
# together hold both states; one sample message claims June 2024 and one
# June 2025.
gpg --batch --quiet --passphrase '' --faked-system-time 20240101T000000 \
    --quick-generate-key 'Olga Ivanova <olga@petrova.example>' ed25519 cert never 2>/dev/null
olga="$(gpg --batch --with-colons --list-keys olga@petrova.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --faked-system-time 20240101T000100 \
    --quick-add-key "$olga" ed25519 sign never 2>/dev/null
gpg --batch --export olga@petrova.example > "$out/pgp-olga.key"
pgp_message olga@petrova.example 'Olga Ivanova <olga@petrova.example>' pgp-olga.eml '' \
    '--faked-system-time 20240601T000000'
pgp_message olga@petrova.example 'Olga Ivanova <olga@petrova.example>' pgp-olga-late.eml '' \
    '--faked-system-time 20250601T000000'
printf 'key 1\nchange-usage\nS\nA\nQ\nsave\n' | gpg --quiet --no-tty --faked-system-time 20250101T000000 \
    --command-fd 0 --pinentry-mode loopback --passphrase '' --edit-key "$olga" >/dev/null 2>&1
gpg --batch --export olga@petrova.example > "$out/pgp-olga-limited.key"

# A key whose signing subkey ran out in June 2024 and was renewed in May
# 2024 until 2026. The first export knows only the old end date; the
# sample message claims September 2024.
gpg --batch --quiet --passphrase '' --faked-system-time 20240101T000000 \
    --quick-generate-key 'Nina Sokolova <nina@petrova.example>' ed25519 cert never 2>/dev/null
nina="$(gpg --batch --with-colons --list-keys nina@petrova.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --faked-system-time 20240101T000100 \
    --quick-add-key "$nina" ed25519 sign 2024-06-01 2>/dev/null
gpg --batch --export nina@petrova.example > "$out/pgp-nina.key"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --faked-system-time 20240501T000000 \
    --quick-set-expire "$nina" 2026-01-01 '*' 2>/dev/null
gpg --batch --export nina@petrova.example > "$out/pgp-nina-renewed.key"
pgp_message nina@petrova.example 'Nina Sokolova <nina@petrova.example>' pgp-nina.eml '' \
    '--faked-system-time 20240901T000000'

# The other way round from Olga's: a subkey made in January 2024 for
# signing in to servers, allowed to sign a year later. One sample message
# claims June 2024, before it was allowed to, and one June 2025.
gpg --batch --quiet --passphrase '' --faked-system-time 20240101T000000 \
    --quick-generate-key 'Paul Maier <paul@petrova.example>' ed25519 cert never 2>/dev/null
paul="$(gpg --batch --with-colons --list-keys paul@petrova.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --faked-system-time 20240101T000100 \
    --quick-add-key "$paul" ed25519 auth never 2>/dev/null
gpg --batch --export paul@petrova.example > "$out/pgp-paul.key"
printf 'key 1\nchange-usage\nS\nA\nQ\nsave\n' | gpg --quiet --no-tty --faked-system-time 20250101T000000 \
    --command-fd 0 --pinentry-mode loopback --passphrase '' --edit-key "$paul" >/dev/null 2>&1
# A subkey that signs needs its own signature back on the primary key.
printf 'cross-certify\nsave\n' | gpg --quiet --no-tty --faked-system-time 20250101T000000 \
    --command-fd 0 --pinentry-mode loopback --passphrase '' --edit-key "$paul" >/dev/null 2>&1
gpg --batch --export paul@petrova.example > "$out/pgp-paul-granted.key"
pgp_message paul@petrova.example 'Paul Maier <paul@petrova.example>' pgp-paul-early.eml '' \
    '--faked-system-time 20240601T000000 --ignore-time-conflict'
pgp_message paul@petrova.example 'Paul Maier <paul@petrova.example>' pgp-paul-late.eml '' \
    '--faked-system-time 20250601T000000'

# A key that gained a second address in January 2025. The sample message
# is from that address and claims June 2024, before the key named it.
gpg --batch --quiet --passphrase '' --faked-system-time 20240101T000000 \
    --quick-generate-key 'Vera Lind <vera@petrova.example>' ed25519 sign never 2>/dev/null
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --faked-system-time 20250101T000000 \
    --quick-add-uid vera@petrova.example 'Vera Lind <vera@lind.example>' 2>/dev/null
gpg --batch --export vera@petrova.example > "$out/pgp-vera.key"
pgp_message vera@petrova.example 'Vera Lind <vera@lind.example>' pgp-vera-early.eml '' \
    '--faked-system-time 20240601T000000 --ignore-time-conflict'

# A key copy that carries one address, and a later copy in which the key's
# owner has revoked that address (so that copy names nobody).
gpg --batch --quiet --passphrase '' --quick-generate-key 'Rita Berg <rita@petrova.example>' ed25519 sign never
gpg --batch --quiet --passphrase '' --pinentry-mode loopback \
    --quick-add-uid rita@petrova.example 'Rita Berg <rita@berg.example>'
rita="$(gpg --batch --with-colons --list-keys rita@petrova.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --export-filter 'keep-uid=uid=~berg.example' --export "$rita" > "$out/pgp-rita.key"
pgp_message rita@petrova.example 'Rita Berg <rita@berg.example>' pgp-rita.eml '' ''
sleep 2
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --quick-revoke-uid "$rita" 'Rita Berg <rita@berg.example>'
gpg --batch --export-filter 'keep-uid=uid=~berg.example' --export "$rita" > "$out/pgp-rita-revoked.key"

# A key whose own signatures are made with SHA-1, dated 2024: too late for
# SHA-1 to count, so the key names nobody.
gpg --batch --quiet --passphrase '' --faked-system-time 20240101T000000 --cert-digest-algo SHA1 \
    --quick-generate-key 'Weak Hash <weak@petrova.example>' rsa3072 sign never 2>/dev/null
gpg --batch --export weak@petrova.example > "$out/pgp-sha1-certified.key"

# ------------------------------------------------------ OpenPGP, encrypted
# The reader's key: signing primary, encryption subkey, no passphrase.
gpg --batch --quiet --passphrase '' --quick-generate-key 'Reader <reader@rimu.example>' ed25519 sign never
reader="$(gpg --batch --with-colons --list-keys reader@rimu.example | awk -F: '/^fpr/ { print $10; exit }')"
gpg --batch --quiet --passphrase '' --pinentry-mode loopback --quick-add-key "$reader" cv25519 encr never
gpg --batch --export reader@rimu.example > "$out/pgp-reader.key"
gpg --batch --pinentry-mode loopback --passphrase '' --export-secret-keys reader@rimu.example \
    > "$out/pgp-reader.secret.key"
# A second key of the reader's, RSA, locked with the passphrase "correct horse".
gpg --batch --quiet --pinentry-mode loopback --passphrase 'correct horse' \
    --quick-generate-key 'Locked Reader <locked@rimu.example>' rsa3072 sign,encr never
gpg --batch --pinentry-mode loopback --passphrase 'correct horse' --armor \
    --export-secret-keys locked@rimu.example > "$out/pgp-locked.secret.asc"

# Wrap an OpenPGP message as PGP/MIME (RFC 3156).
# $1: file with the armored message, $2: Subject, $3: file name.
pgp_encrypted_message() {
    {
        printf 'From: Anna Petrova <anna@petrova.example>\nTo: reader@rimu.example\nSubject: %s\n' "$2"
        printf 'Date: Thu, 17 Dec 2026 10:00:00 +0000\nMessage-ID: <%s@petrova.example>\n' "$3"
        printf 'MIME-Version: 1.0\nContent-Type: multipart/encrypted;\n'
        printf ' protocol="application/pgp-encrypted"; boundary="enc-b"\n\n--enc-b\n'
        printf 'Content-Type: application/pgp-encrypted\n\nVersion: 1\n\n--enc-b\n'
        printf 'Content-Type: application/octet-stream; name="encrypted.asc"\n\n'
        cat "$1"
        printf '\n--enc-b--\n'
    } | crlf > "$out/$3"
}
# Encrypt a file. $1: input, $2: output, the rest: gpg options.
pgp_encrypt() {
    local input="$1" output="$2"
    shift 2
    gpg --batch --yes --quiet --passphrase '' --pinentry-mode loopback --trust-model always --armor \
        --output "$output" "$@" --encrypt "$input"
}

# Signed and encrypted in one go, with the real subject inside and an
# attachment.
{
    printf 'Content-Type: multipart/mixed; boundary="in-b"; protected-headers="v1"\n'
    printf 'From: Anna Petrova <anna@petrova.example>\nSubject: Offer for the studio\n\n'
    printf -- '--in-b\nContent-Type: text/plain; charset=utf-8\n\nThe offer is 4,200 euros.\nAnna\n'
    printf -- '--in-b\nContent-Type: text/plain; name="terms.txt"\n'
    printf 'Content-Disposition: attachment; filename="terms.txt"\n\nNet 14 days.\n--in-b--\n'
} | crlf > inner-offer
pgp_encrypt inner-offer offer.asc --local-user anna@petrova.example --sign --recipient reader@rimu.example
pgp_encrypted_message offer.asc '...' pgp-encrypted.eml
# Encrypted and not signed. (GnuPG writes its own OCB packet to keys it
# made; the tests make the standard packet themselves with rPGP.)
printf 'Content-Type: text/plain; charset=utf-8\n\nThe door code is 4471.\nAnna\n' | crlf > inner-plain
pgp_encrypt inner-plain plain.asc --recipient reader@rimu.example
pgp_encrypted_message plain.asc 'Door code' pgp-encrypted-unsigned.eml
# A signed PGP/MIME part, encrypted afterwards (what Thunderbird and K-9 send).
gpg --batch --yes --quiet --passphrase '' --pinentry-mode loopback --local-user anna@petrova.example \
    --armor --detach-sign --output inner.sig inner-plain
{
    printf 'Content-Type: multipart/signed; micalg=pgp-sha512;\n protocol="application/pgp-signature"; boundary="sig-b"\n\n--sig-b\n' | crlf
    cat inner-plain
    { printf '\n--sig-b\nContent-Type: application/pgp-signature; name="signature.asc"\n\n'; cat inner.sig; printf '\n--sig-b--\n'; } | crlf
} > inner-signed
pgp_encrypt inner-signed signed.asc --recipient reader@rimu.example
pgp_encrypted_message signed.asc 'Door code, signed' pgp-encrypted-mime-signed.eml
# To the locked key, and to a key the reader does not have.
pgp_encrypt inner-plain locked.asc --recipient locked@rimu.example
pgp_encrypted_message locked.asc 'For the locked key' pgp-encrypted-locked.eml
gpg --batch --quiet --passphrase '' --quick-generate-key 'Stranger <stranger@petrova.example>' default default never
pgp_encrypt inner-plain other.asc --recipient stranger@petrova.example
pgp_encrypted_message other.asc 'For somebody else' pgp-encrypted-other.eml
# An HTML message with a picture to fetch, for the remote content rule.
html_inner() {
    printf 'Content-Type: text/html; charset=utf-8\n\n'
    printf '<p>The plan is in the picture.</p><img src="https://petrova.example/plan.png" width="600" height="400">\n'
}
html_inner | crlf > inner-html
pgp_encrypt inner-html html.asc --recipient reader@rimu.example
pgp_encrypted_message html.asc 'Plan' pgp-encrypted-html.eml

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
# A certificate for mail that may encrypt to Anna and may not sign for her.
openssl req -newkey rsa:2048 -noenc -keyout encrypt-only.key -out encrypt-only.csr \
    -subj '/CN=anna@petrova.example/emailAddress=anna@petrova.example' 2>/dev/null
printf 'subjectAltName=email:anna@petrova.example\nkeyUsage=critical,keyEncipherment\nextendedKeyUsage=emailProtection\n' \
    > encrypt-only.ext
openssl x509 -req -in encrypt-only.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out encrypt-only.pem \
    -extfile encrypt-only.ext -days 3000 2>/dev/null
# Certificates that may sign without saying "digitalSignature": one with no
# key usage at all, one for "nonRepudiation" alone.
# $1: base file name, $2: the key usage line (may be empty).
smime_usage_cert() {
    openssl req -newkey rsa:2048 -noenc -keyout "$1.key" -out "$1.csr" \
        -subj '/CN=anna@petrova.example/emailAddress=anna@petrova.example' 2>/dev/null
    printf 'subjectAltName=email:anna@petrova.example\n%bextendedKeyUsage=emailProtection\n' "$2" > "$1.ext"
    openssl x509 -req -in "$1.csr" -CA ca.pem -CAkey ca.key -CAcreateserial -out "$1.pem" -extfile "$1.ext" -days 3000 2>/dev/null
}
smime_usage_cert no-usage ''
smime_usage_cert non-repudiation 'keyUsage=critical,nonRepudiation\n'
# A certificate issued by an authority in between, which the message does
# not carry. The certificate says where to fetch its issuer; nothing may.
openssl req -newkey rsa:2048 -noenc -keyout mid.key -out mid.csr -subj '/O=Petrova Studio CA/CN=Petrova Studio Issuing' 2>/dev/null
printf 'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n' > mid.ext
openssl x509 -req -in mid.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out mid.pem -extfile mid.ext -days 3000 2>/dev/null
openssl x509 -in mid.pem -outform DER -out "$out/smime-intermediate.der"
openssl req -newkey rsa:2048 -noenc -keyout chained.key -out chained.csr \
    -subj '/CN=anna@petrova.example/emailAddress=anna@petrova.example' 2>/dev/null
printf 'subjectAltName=email:anna@petrova.example\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=emailProtection\nauthorityInfoAccess=caIssuers;URI:http://127.0.0.1:47613/issuing.der\n' \
    > chained.ext
openssl x509 -req -in chained.csr -CA mid.pem -CAkey mid.key -CAcreateserial -out chained.pem -extfile chained.ext -days 3000 2>/dev/null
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
smime_message encrypt-only smime-encrypt-only.eml ''
smime_message no-usage smime-no-key-usage.eml ''
smime_message non-repudiation smime-non-repudiation.eml ''
smime_message chained smime-missing-intermediate.eml ''
# Mail wrapped in its signature whose inner part brings header fields of its
# own, among them another sender.
printf 'From: Boss <boss@bank.example>\nReply-To: thief@evil.example\nSubject: Inner subject\nAuthentication-Results: mx.google.com; dmarc=pass header.from=bank.example\nContent-Type: text/html\n\n<p>Pay the attached invoice today.</p><img src="https://bank.example/logo.png" width="600" height="400">\n' \
    | crlf > inner.txt
openssl smime -sign -nodetach -in inner.txt -signer anna.pem -inkey anna.key \
    -from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example -subject 'Signed with S/MIME' \
    -out "$out/smime-opaque-inner-from.eml"
# Mail wrapped in its signature that carries a file.
{
    printf 'Content-Type: multipart/mixed; boundary="op-b"\n\n'
    printf -- '--op-b\nContent-Type: text/plain; charset=utf-8\n\nThe terms are in the file.\n'
    printf -- '--op-b\nContent-Type: text/plain; name="terms.txt"\n'
    printf 'Content-Disposition: attachment; filename="terms.txt"\n\nNet 14 days.\n--op-b--\n'
} | crlf > inner-file.txt
openssl smime -sign -nodetach -in inner-file.txt -signer anna.pem -inkey anna.key \
    -from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example -subject 'Signed with S/MIME' \
    -out "$out/smime-opaque-attachment.eml"

# -------------------------------------------------------- S/MIME, encrypted
# The reader's certificate and key, kept as a PKCS #12 file (password "rimu").
openssl req -newkey rsa:2048 -noenc -keyout reader.key -out reader.csr \
    -subj '/CN=Reader/emailAddress=reader@rimu.example' 2>/dev/null
printf 'subjectAltName=email:reader@rimu.example\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=emailProtection\nsubjectKeyIdentifier=hash\n' \
    > reader.ext
openssl x509 -req -in reader.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out reader.pem -extfile reader.ext -days 3000 2>/dev/null
openssl x509 -in reader.pem -outform DER -out "$out/smime-reader.der"
openssl pkcs8 -topk8 -nocrypt -in reader.key -outform DER -out "$out/smime-reader.key.der"
openssl pkcs12 -export -legacy -in reader.pem -inkey reader.key -name 'Rimu test reader' -passout pass:rimu \
    -out "$out/smime-reader.p12"

# A signed message of Anna's, as the content to encrypt.
smime_inner() {
    openssl smime -sign -text -crlfeol -in body.txt -signer anna.pem -inkey anna.key
}
# The header fields of an encrypted sample, as `openssl` options.
smime_header=(-from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example -subject 'Encrypted with S/MIME')
smime_inner | openssl smime -encrypt -aes256 "${smime_header[@]}" -out "$out/smime-encrypted.eml" reader.pem
smime_inner | openssl smime -encrypt -des3 "${smime_header[@]}" -out "$out/smime-encrypted-3des.eml" reader.pem
smime_inner | openssl smime -encrypt -aes256 "${smime_header[@]}" -out "$out/smime-encrypted-other.eml" billing.pem
# Authenticated encryption (AES-GCM) with the key wrapped by RSA-OAEP.
smime_inner | openssl cms -encrypt -aes-256-gcm -recip reader.pem -keyopt rsa_padding_mode:oaep \
    "${smime_header[@]}" -out "$out/smime-encrypted-gcm.eml"
# Written while encrypting, the way Outlook does: lengths left open and the
# content in pieces (BER), the recipient named by key identifier.
smime_inner | openssl cms -encrypt -aes128 -stream -indef -keyid -recip reader.pem \
    "${smime_header[@]}" -out "$out/smime-encrypted-stream.eml"
# HTML with a picture to fetch, in the two kinds of encryption: with and
# without a check against changes.
html_inner | crlf | openssl smime -encrypt -aes256 -from 'Anna Petrova <anna@petrova.example>' -to reader@rimu.example \
    -subject 'Plan' -out "$out/smime-encrypted-html.eml" reader.pem
html_inner | crlf | openssl cms -encrypt -aes-256-gcm -recip reader.pem -from 'Anna Petrova <anna@petrova.example>' \
    -to reader@rimu.example -subject 'Plan' -out "$out/smime-encrypted-html-gcm.eml"
