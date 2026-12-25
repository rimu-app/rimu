-- What was restored from a backup and still waits for its mail. A backup
-- names messages by their Message-ID, because row ids change when the mail
-- is downloaded again; these rows are tied to a message as it is stored
-- (see src/waiting.rs). See "Backup and recovery" in docs/architecture.md.

-- A snoozed conversation none of whose messages is stored yet.
CREATE TABLE waiting_snooze (
    id          INTEGER PRIMARY KEY,
    account_id  INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- As in `snooze`.
    until       INTEGER NOT NULL,
    returned_at INTEGER
);
CREATE INDEX waiting_snooze_by_account ON waiting_snooze (account_id);

-- The messages the conversation is known by; the first one stored ties it.
CREATE TABLE waiting_snooze_message (
    message_id TEXT NOT NULL,
    snooze_id  INTEGER NOT NULL REFERENCES waiting_snooze(id) ON DELETE CASCADE,
    PRIMARY KEY (message_id, snooze_id)
) WITHOUT ROWID;
CREATE INDEX waiting_snooze_message_by_snooze ON waiting_snooze_message (snooze_id);

-- The message a restored draft answers or forwards. The row stays with the
-- draft, so a window that was open since before the message was stored does
-- not lose the link when it saves.
CREATE TABLE waiting_draft_link (
    draft_id   INTEGER NOT NULL REFERENCES draft(id) ON DELETE CASCADE,
    -- 'reply' or 'forward'.
    kind       TEXT NOT NULL,
    message_id TEXT NOT NULL,
    PRIMARY KEY (draft_id, kind)
) WITHOUT ROWID;
CREATE INDEX waiting_draft_link_by_message ON waiting_draft_link (message_id);

-- Raw message files that were on this Mac when the database was made anew.
-- Sync takes a message from here instead of downloading it when the server
-- says it has the same size and Message-ID (see src/kept_files.rs).
CREATE TABLE kept_file (
    content_hash BLOB PRIMARY KEY,
    -- The account it belongs to; NULL when the old database could not say.
    account_id   INTEGER REFERENCES account(id) ON DELETE CASCADE,
    -- Without angle brackets; '' for a message without one.
    message_id   TEXT NOT NULL,
    size         INTEGER NOT NULL,
    -- When the row was made, Unix seconds.
    added_at     INTEGER NOT NULL
);
CREATE INDEX kept_file_by_size ON kept_file (size, message_id);

-- Message ids start above this one. The app remembers message ids outside
-- the store (the newest one it notified about); in a database made anew
-- they would otherwise start at 1 again and name other messages.
CREATE TABLE message_id_floor (
    one INTEGER PRIMARY KEY CHECK (one = 1),
    id  INTEGER NOT NULL
);
