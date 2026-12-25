-- Drafts whose account was removed and that no account has yet. Nothing that
-- works for an account (lists, sync, upload, search) reads this table, so a
-- draft in it is never taken for one of an account.
CREATE TABLE left_draft (
    -- The id it had in `draft`, or the next one there: no draft has it again.
    id             INTEGER PRIMARY KEY,
    -- As in `draft`.
    to_list        TEXT NOT NULL DEFAULT '',
    cc_list        TEXT NOT NULL DEFAULT '',
    bcc_list       TEXT NOT NULL DEFAULT '',
    subject        TEXT NOT NULL DEFAULT '',
    markdown       TEXT NOT NULL DEFAULT '',
    quoted_html    TEXT,
    quoted_text    TEXT,
    adds_signature INTEGER,
    in_reply_to    INTEGER REFERENCES message(id) ON DELETE SET NULL,
    forward_of     INTEGER REFERENCES message(id) ON DELETE SET NULL,
    updated_at     INTEGER NOT NULL
);

-- Their files, as in `draft_attachment`.
CREATE TABLE left_draft_attachment (
    draft_id         INTEGER NOT NULL REFERENCES left_draft(id) ON DELETE CASCADE,
    ord              INTEGER NOT NULL,
    filename         TEXT NOT NULL,
    mime             TEXT NOT NULL,
    inline_cid       TEXT,
    content_hash     BLOB NOT NULL,
    reduce_file_size INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (draft_id, ord)
) WITHOUT ROWID;
