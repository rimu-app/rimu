-- The address book has one row per mailbox (`rimu_model::mailbox_key`), and
-- each message is counted in it at most once. What was counted before is
-- counted again from the stored mail (`Core::count_people_step`). Until then
-- people keep their names, so they are still suggested. An address with a
-- character outside ASCII was stored in lower case, which can be somebody
-- else's; it comes back with its mail.
CREATE TABLE contact (
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- What two spellings of one mailbox share.
    mailbox    TEXT NOT NULL,
    -- The address as mail has it.
    email      TEXT NOT NULL,
    -- The same in lower case, for typed text.
    lowered    TEXT NOT NULL,
    -- Most recent display name seen for the address.
    name       TEXT,
    -- Messages received from this address.
    received   INTEGER NOT NULL DEFAULT 0,
    -- Messages the user sent to this address.
    sent       INTEGER NOT NULL DEFAULT 0,
    -- Date of the newest of them, Unix seconds.
    last_seen  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (account_id, mailbox)
) WITHOUT ROWID;
INSERT INTO contact (account_id, mailbox, email, lowered, name)
SELECT account_id, email, email, email, name FROM address WHERE email NOT GLOB '*[^ -~]*';
DROP TABLE address;
ALTER TABLE contact RENAME TO address;

-- How the people of a message are counted: 0 not (yet), 1 its authors, 2 its
-- recipients, 3 its recipients and the blind copies its outbox entry named.
ALTER TABLE message ADD COLUMN counted INTEGER NOT NULL DEFAULT 0;
CREATE INDEX message_uncounted ON message (id) WHERE counted = 0;

-- The authors a received message is counted for (`rimu_model::mailbox_key`),
-- when it is not just the one in `message.from_email`.
CREATE TABLE message_author (
    message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    mailbox    TEXT NOT NULL,
    PRIMARY KEY (message_id, mailbox)
) WITHOUT ROWID;
