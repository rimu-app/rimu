-- Messages of which the keyword index or the vector store may hold a text
-- they no longer have: they were deleted, or changed, after they were
-- indexed. A row is written in the transaction of the change itself, so it
-- is there whenever the change is. While it is, the searches pass over what
-- the index holds of the message; the core clears a column once the index
-- no longer has the old text.
CREATE TABLE stale_index (
  -- The message, which may be gone.
  message_id INTEGER PRIMARY KEY,
  -- A new random number for every change: what an index did about an earlier
  -- one says nothing about a later one.
  change INTEGER NOT NULL,
  -- Whether the keyword index may hold the old text.
  keywords INTEGER NOT NULL,
  -- Whether the vector store may hold vectors of the old text.
  vectors INTEGER NOT NULL
);
CREATE INDEX stale_index_keywords ON stale_index (message_id) WHERE keywords = 1;

CREATE TRIGGER stale_index_message_deleted AFTER DELETE ON message
BEGIN
  INSERT OR REPLACE INTO stale_index (message_id, change, keywords, vectors) VALUES (OLD.id, random(), 1, 1);
END;

-- Encrypted mail that may not be searched by what is inside is indexed
-- again: a vector of that text may have stayed when the choice was changed.
INSERT INTO stale_index (message_id, change, keywords, vectors)
SELECT id, random(), 1, 1 FROM message
WHERE encrypted = 1
  AND NOT EXISTS (SELECT 1 FROM setting WHERE name = 'search-encrypted-mail' AND value = '1');

-- Entries of messages deleted until now are looked for once (a note about
-- them could get lost before).
INSERT OR REPLACE INTO setting (name, value) VALUES ('index-leftovers', '1');
