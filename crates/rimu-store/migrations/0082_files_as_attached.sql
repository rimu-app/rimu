-- What a message waiting in the outbox does not say about the files the user
-- attached, so that the draft it becomes when it is taken back has them as
-- they were: a picture sent as a smaller copy is only that copy there, and
-- one shown in the text has no name.
CREATE TABLE outbox_file (
    outbox_id        INTEGER NOT NULL REFERENCES outbox(id) ON DELETE CASCADE,
    ord              INTEGER NOT NULL,
    -- Which file of the message it is: the picture in the text with this
    -- content id, or else the regular attachment at this place, from 0.
    inline_cid       TEXT,
    place            INTEGER NOT NULL,
    filename         TEXT NOT NULL,
    mime             TEXT NOT NULL,
    reduce_file_size INTEGER NOT NULL DEFAULT 0,
    -- The bytes as attached; NULL when the message has the same.
    content_hash     BLOB,
    PRIMARY KEY (outbox_id, ord)
) WITHOUT ROWID;

-- The smaller copies the message had of the pictures of the draft it became,
-- as long as nothing in the draft changes: Undo of Cancel sends the same
-- message again.
CREATE TABLE draft_sent_copy (
    draft_id     INTEGER NOT NULL REFERENCES draft(id) ON DELETE CASCADE,
    -- That of the picture in `draft_attachment`.
    ord          INTEGER NOT NULL,
    filename     TEXT NOT NULL,
    mime         TEXT NOT NULL,
    content_hash BLOB NOT NULL,
    PRIMARY KEY (draft_id, ord)
) WITHOUT ROWID;
