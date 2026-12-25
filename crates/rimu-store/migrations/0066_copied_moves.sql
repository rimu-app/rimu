-- Copies made for a move on a server without MOVE: such a move is a COPY, a
-- deletion mark and an EXPUNGE, and can stop after the first of them. One row
-- per COPY, written before it is sent and dropped when the whole move is done
-- or the copy turns out not to be there. What is left names the one copy that
-- is too many while the message is somewhere else as well. There are hardly
-- ever any rows, so no index is needed.
CREATE TABLE copied_move (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    message_id  INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
    -- Where the copy goes.
    mailbox_id  INTEGER NOT NULL REFERENCES mailbox(id) ON DELETE CASCADE,
    uidvalidity INTEGER NOT NULL,
    -- The copy's UID: from COPYUID, until then the UIDNEXT asked for right
    -- before the COPY.
    uid         INTEGER NOT NULL,
    -- 0 while the server may not have carried out the COPY at all.
    made        INTEGER NOT NULL DEFAULT 0
);
