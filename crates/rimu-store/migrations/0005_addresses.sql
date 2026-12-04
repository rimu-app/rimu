-- People seen in mail, for recipient autocomplete.
CREATE TABLE address (
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- Lower-cased e-mail address.
    email      TEXT NOT NULL,
    -- Most recent display name seen for the address.
    name       TEXT,
    -- Messages received from this address.
    received   INTEGER NOT NULL DEFAULT 0,
    -- Messages the user sent to this address.
    sent       INTEGER NOT NULL DEFAULT 0,
    -- Date of the newest message involving the address, Unix seconds.
    last_seen  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (account_id, email)
) WITHOUT ROWID;
