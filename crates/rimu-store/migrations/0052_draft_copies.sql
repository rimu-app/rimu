-- The server copies known to hold a version of a local draft: the one it
-- was opened from and every one uploaded from here. Another client can save
-- its own version under the same Message-ID; only these copies are hidden
-- behind the draft and replaced or removed with it. The rows belong to the
-- draft (or draft_tombstone) with that Message-ID.
CREATE TABLE draft_copy (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id   INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- The draft's Message-ID, which the copy itself need not have.
    message_id   TEXT NOT NULL,
    -- Where the copy is; NULL while that is unknown and once it was deleted.
    mailbox_id   INTEGER REFERENCES mailbox(id) ON DELETE SET NULL,
    uidvalidity  INTEGER,
    uid          INTEGER,
    content_hash BLOB NOT NULL,
    -- When it was uploaded or taken for the draft's own, Unix seconds.
    added_at     INTEGER NOT NULL DEFAULT (CAST(strftime('%s', 'now') AS INTEGER))
);
CREATE INDEX draft_copy_by_draft ON draft_copy (account_id, message_id);

-- Drafts a sync dropped because their server copy was replaced, sent or
-- deleted by another client. A window can still hold one: saving under its
-- id brings it back as a draft of its own.
CREATE TABLE draft_dropped (
    draft_id INTEGER PRIMARY KEY,
    -- The revision it was at, so that a draft brought back goes on from it.
    revision INTEGER NOT NULL
);
