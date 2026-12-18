-- The addresses each OpenPGP key was learned for. A key can name several
-- addresses in its user ids; only an address that itself announced the key
-- (in mail whose sender was vouched for) is taken as the key's owner.
CREATE TABLE pgp_key_address (
    fingerprint TEXT NOT NULL REFERENCES pgp_key (fingerprint) ON DELETE CASCADE,
    -- The address that announced the key, lower-case.
    email       TEXT NOT NULL,
    -- How this address announced it: 'autocrypt' (a header of its own mail).
    source      TEXT NOT NULL,
    -- When this address first announced it, Unix seconds.
    first_seen  INTEGER NOT NULL,
    PRIMARY KEY (fingerprint, email)
) WITHOUT ROWID;

-- Keys learned before this table: the one address each was learned for.
INSERT INTO pgp_key_address (fingerprint, email, source, first_seen)
SELECT fingerprint, email, source, first_seen FROM pgp_key;
