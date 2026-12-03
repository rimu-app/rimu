-- Drafts are mirrored into the server's Drafts mailbox.
-- The stable Message-ID under which a draft's versions are uploaded.
ALTER TABLE draft ADD COLUMN message_id TEXT;
-- 1 while the saved content has not been uploaded yet.
ALTER TABLE draft ADD COLUMN dirty INTEGER NOT NULL DEFAULT 1;

-- Drafts that were sent or discarded locally and still have to be removed
-- from the server.
CREATE TABLE draft_tombstone (
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    message_id TEXT NOT NULL,
    PRIMARY KEY (account_id, message_id)
) WITHOUT ROWID;
