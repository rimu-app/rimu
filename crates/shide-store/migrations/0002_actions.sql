-- The offline action queue. Each row is a user action that has already been
-- applied to the local rows and still has to be replayed to the server.

CREATE TABLE action (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id      INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    kind            TEXT NOT NULL,
    -- The copy acted on, as it was before the action.
    mailbox_id      INTEGER NOT NULL REFERENCES mailbox(id) ON DELETE CASCADE,
    uid             INTEGER NOT NULL,
    message_id      INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    prev_flags      INTEGER NOT NULL,
    -- set_flags: bits to add and to remove.
    add_flags       INTEGER NOT NULL DEFAULT 0,
    remove_flags    INTEGER NOT NULL DEFAULT 0,
    -- move: where to.
    dest_mailbox_id INTEGER REFERENCES mailbox(id) ON DELETE CASCADE,
    -- Unix seconds before which the action is not sent (the undo window).
    not_before      INTEGER NOT NULL,
    attempts        INTEGER NOT NULL DEFAULT 0,
    last_error      TEXT
);
CREATE INDEX action_by_copy ON action (mailbox_id, uid);
