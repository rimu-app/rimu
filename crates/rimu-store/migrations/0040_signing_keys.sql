-- Public keys and certificates of the people who write to the user, for
-- checking the signatures on their mail. Nothing private is kept here.

-- OpenPGP public keys Rimu has learned.
CREATE TABLE pgp_key (
    -- The primary key's fingerprint, upper-case hex.
    fingerprint TEXT PRIMARY KEY,
    -- The address the key was learned for, lower-case.
    email       TEXT NOT NULL,
    -- The key, binary.
    key         BLOB NOT NULL,
    -- Where it came from: 'autocrypt' (a header of the sender's own mail).
    source      TEXT NOT NULL,
    -- When it was first seen, Unix seconds.
    first_seen  INTEGER NOT NULL
);

-- The key ids of each stored key: its primary key and every subkey. A
-- signature names its maker by one of these.
CREATE TABLE pgp_key_id (
    -- 16 upper-case hex characters.
    key_id      TEXT NOT NULL,
    fingerprint TEXT NOT NULL REFERENCES pgp_key (fingerprint) ON DELETE CASCADE,
    PRIMARY KEY (key_id, fingerprint)
) WITHOUT ROWID;

-- S/MIME certificates seen on mail whose signature held, kept for writing
-- encrypted mail to their owners later.
CREATE TABLE smime_certificate (
    -- The address the certificate names that the mail came from, lower-case.
    email       TEXT NOT NULL,
    -- The certificate, DER.
    certificate BLOB NOT NULL,
    -- The end of its validity, Unix seconds.
    not_after   INTEGER NOT NULL,
    -- When it was first seen, Unix seconds.
    first_seen  INTEGER NOT NULL,
    PRIMARY KEY (email, certificate)
) WITHOUT ROWID;
