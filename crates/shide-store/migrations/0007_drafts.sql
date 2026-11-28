-- Drafts being written. Local for now; syncing them to the server's Drafts
-- mailbox comes later.
CREATE TABLE draft (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- Address lists, one address per line.
    to_list     TEXT NOT NULL DEFAULT '',
    cc_list     TEXT NOT NULL DEFAULT '',
    bcc_list    TEXT NOT NULL DEFAULT '',
    subject     TEXT NOT NULL DEFAULT '',
    markdown    TEXT NOT NULL DEFAULT '',
    -- The message being replied to, if any and if it still exists.
    in_reply_to INTEGER REFERENCES message(id) ON DELETE SET NULL,
    updated_at  INTEGER NOT NULL
);

-- Files attached to a draft; the bytes sit in the blob store.
CREATE TABLE draft_attachment (
    draft_id     INTEGER NOT NULL REFERENCES draft(id) ON DELETE CASCADE,
    ord          INTEGER NOT NULL,
    filename     TEXT NOT NULL,
    mime         TEXT NOT NULL,
    -- Content id for an image shown inside the text; NULL for a regular attachment.
    inline_cid   TEXT,
    content_hash BLOB NOT NULL,
    PRIMARY KEY (draft_id, ord)
) WITHOUT ROWID;
