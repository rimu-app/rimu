#!/bin/bash
# Makes the public keys the tests of encrypting with OpenPGP cannot make
# themselves: the files named `pgp-recipient-*` in this directory. The
# private keys are thrown away. Needs `gpg` on the PATH.
#
# - `pgp-recipient-expired.key`: signs and encrypts, names
#   tomas@ruiz.example, valid from January to June 2020.
#
# Usage: ./make-pgp-recipients.sh
set -euo pipefail

out="$(cd "$(dirname "$0")" && pwd)"
GNUPGHOME="$(mktemp -d /tmp/rimu-gpg.XXXXXX)"
export GNUPGHOME
trap 'gpgconf --kill all; rm -rf "$GNUPGHOME"' EXIT

gpg --batch --quiet --passphrase '' --faked-system-time 20200101T000000 \
    --quick-generate-key 'Tomás Ruiz <tomas@ruiz.example>' future-default default 2020-06-01
gpg --batch --export tomas@ruiz.example > "$out/pgp-recipient-expired.key"
echo "made pgp-recipient-* in $out"
