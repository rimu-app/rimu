-- Encrypted mail (PGP/MIME and S/MIME).
--
-- `encrypted` marks a message whose body is encrypted, so the messages a
-- change of keys or of the search setting touches can be found without
-- reading every file. Messages stored before this column are marked by
-- what their rows already say: an encrypted message was listed with its
-- encrypted body as an attachment. A message marked here by mistake does
-- no harm: its bytes are looked at again before anything is done to it.
ALTER TABLE message ADD COLUMN encrypted INTEGER NOT NULL DEFAULT 0;

UPDATE message SET encrypted = 1
WHERE id IN (
    SELECT message_id FROM attachment
    WHERE lower(mime) IN ('application/pgp-encrypted', 'application/pkcs7-mime', 'application/x-pkcs7-mime')
);

-- No index: the marked messages are listed only when keys or the search
-- setting change, and one pass over the table is quick enough for that.

-- Choices that the core must know before the app tells it anything (they
-- decide what is written while mail is synced), by name.
CREATE TABLE setting (
    name  TEXT PRIMARY KEY,
    value TEXT NOT NULL
) WITHOUT ROWID;
