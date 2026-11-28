-- Shide store schema, version 1. Metadata only: message bodies live in raw
-- files addressed by `message.content_hash`.

CREATE TABLE account (
    id           INTEGER PRIMARY KEY,
    email        TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL DEFAULT '',
    imap_host    TEXT,
    imap_port    INTEGER
);

CREATE TABLE mailbox (
    id            INTEGER PRIMARY KEY,
    account_id    INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    name          TEXT NOT NULL,
    role          TEXT,
    uidvalidity   INTEGER,
    uidnext       INTEGER,
    highestmodseq INTEGER,
    UNIQUE (account_id, name)
);

CREATE TABLE thread (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE
);

-- One row per unique message. AUTOINCREMENT keeps ids dense and never reused,
-- because they double as document ids in the search indexes.
CREATE TABLE message (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id      INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    content_hash    BLOB NOT NULL,
    message_id      TEXT NOT NULL,
    thread_id       INTEGER NOT NULL REFERENCES thread(id),
    date            INTEGER,
    subject         TEXT NOT NULL DEFAULT '',
    from_name       TEXT,
    from_email      TEXT,
    preview         TEXT NOT NULL DEFAULT '',
    size            INTEGER NOT NULL,
    has_attachments INTEGER NOT NULL DEFAULT 0,
    has_html        INTEGER NOT NULL DEFAULT 0,
    indexed         INTEGER NOT NULL DEFAULT 0,
    embedded        INTEGER NOT NULL DEFAULT 0,
    UNIQUE (account_id, content_hash)
);
CREATE INDEX message_by_thread ON message (thread_id, date);
CREATE INDEX message_unindexed ON message (id) WHERE indexed = 0;
CREATE INDEX message_unembedded ON message (date DESC) WHERE embedded = 0;

-- Message-ID (own, References, In-Reply-To) to thread, for threading.
CREATE TABLE thread_ref (
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    ref        TEXT NOT NULL,
    thread_id  INTEGER NOT NULL REFERENCES thread(id),
    PRIMARY KEY (account_id, ref)
) WITHOUT ROWID;
CREATE INDEX thread_ref_by_thread ON thread_ref (thread_id);

-- One row per copy of a message on the server.
CREATE TABLE mailbox_message (
    mailbox_id INTEGER NOT NULL REFERENCES mailbox(id) ON DELETE CASCADE,
    uid        INTEGER NOT NULL,
    message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    flags      INTEGER NOT NULL DEFAULT 0,
    modseq     INTEGER,
    date       INTEGER,
    PRIMARY KEY (mailbox_id, uid)
) WITHOUT ROWID;
CREATE INDEX mailbox_message_by_message ON mailbox_message (message_id);
CREATE INDEX mailbox_message_list ON mailbox_message (mailbox_id, date DESC, uid DESC);

CREATE TABLE attachment (
    message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    ord        INTEGER NOT NULL,
    filename   TEXT,
    mime       TEXT NOT NULL,
    size       INTEGER NOT NULL,
    content_id TEXT,
    inline     INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (message_id, ord)
) WITHOUT ROWID;
