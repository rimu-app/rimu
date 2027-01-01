-- Whether a draft that is to be encrypted may hold parts of an encrypted
-- original in its text, subject or files that nothing tells apart from what
-- the writer added, as one that came from the server can. The lock is opened
-- only after the writer was asked to check it.
ALTER TABLE draft ADD COLUMN may_hold_original INTEGER NOT NULL DEFAULT 0;
ALTER TABLE left_draft ADD COLUMN may_hold_original INTEGER NOT NULL DEFAULT 0;
