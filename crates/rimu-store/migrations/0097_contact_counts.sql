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
    -- Date of the message that gives the name, Unix seconds.
    named      INTEGER NOT NULL DEFAULT 0,
    -- Of the mail counted here that is not stored any more: the newest name,
    -- the date of the message that gives it, and the newest date.
    past_name  TEXT,
    past_named INTEGER NOT NULL DEFAULT 0,
    past_seen  INTEGER NOT NULL DEFAULT 0,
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
-- Set while a mailbox that was the Drafts mailbox is not read again: which of
-- its messages are still drafts, or still there, is not known until then.
ALTER TABLE mailbox ADD COLUMN was_drafts INTEGER NOT NULL DEFAULT 0;
CREATE TRIGGER mailbox_no_longer_drafts AFTER UPDATE OF role ON mailbox
WHEN old.role IS 'drafts' AND new.role IS NOT 'drafts' BEGIN
    UPDATE mailbox SET was_drafts = 1 WHERE id = new.id;
END;
-- The Message-ID a message was sent with, when the server gave it another.
ALTER TABLE message ADD COLUMN sent_as TEXT;
CREATE INDEX message_sent_as ON message (account_id, sent_as) WHERE sent_as IS NOT NULL;

-- The people a message is counted for, when it is not just the sender in
-- `message.from_email` with its name: the recipients of mail sent, several
-- authors, and one named only the second time.
CREATE TABLE message_person (
    message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    -- As in `address`.
    mailbox    TEXT NOT NULL,
    -- The name the message gives.
    name       TEXT,
    PRIMARY KEY (message_id, mailbox)
) WITHOUT ROWID;
CREATE INDEX message_person_by_mailbox ON message_person (mailbox);

-- Everybody a message went to that was sent before the account had a Sent
-- mailbox to file it in, until the server's copy is stored and counted.
CREATE TABLE sent_envelope (
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- The Message-ID, as in `message`.
    message_id TEXT NOT NULL,
    -- Who sent it, and one of those it went to.
    sender     TEXT NOT NULL,
    email      TEXT NOT NULL,
    PRIMARY KEY (account_id, message_id, email)
) WITHOUT ROWID;
