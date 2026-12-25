-- `copied_move` anew: only a copy the server named (COPYUID) is known to be
-- made by the move, and what to do with it depends on the original, so the
-- row says where that is. What the table held before were guesses at a UID;
-- those copies stay where they are.
DROP TABLE copied_move;
CREATE TABLE copied_move (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    action_id          INTEGER NOT NULL,
    message_id         INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    -- The original.
    source_mailbox_id  INTEGER NOT NULL REFERENCES mailbox(id) ON DELETE CASCADE,
    source_uidvalidity INTEGER NOT NULL,
    source_uid         INTEGER NOT NULL,
    -- Where the copy goes.
    mailbox_id         INTEGER NOT NULL REFERENCES mailbox(id) ON DELETE CASCADE,
    -- Which copy it is, from COPYUID; NULL while the server did not say.
    uidvalidity        INTEGER,
    uid                INTEGER
);
