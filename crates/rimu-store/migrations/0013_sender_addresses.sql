-- Extra addresses (aliases) an account can send from. The account's own
-- address is always one of its sender addresses and is not stored here.
CREATE TABLE account_address (
    account_id   INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- Lower-cased e-mail address.
    email        TEXT NOT NULL,
    -- The name shown to recipients for this address.
    display_name TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (account_id, email)
) WITHOUT ROWID;

-- The address new mail is sent from; NULL means the account's own address.
ALTER TABLE account ADD COLUMN default_from TEXT;

-- The address a draft is sent from; NULL means the account's default.
ALTER TABLE draft ADD COLUMN from_address TEXT;
