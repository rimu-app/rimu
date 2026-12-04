-- The feed for the operating system's search (Spotlight on macOS); see
-- "System search" in docs/architecture.md.

-- 1 once the app has handed the message to the system's index, else 0.
ALTER TABLE message ADD COLUMN system_search INTEGER NOT NULL DEFAULT 0;
CREATE INDEX message_system_search_waiting ON message (date DESC) WHERE system_search = 0;

-- Messages the system's index still holds but should not: deleted here, or
-- now only in Trash, Junk or Drafts. The app removes them and deletes the row.
CREATE TABLE system_search_removed (
    message_id INTEGER PRIMARY KEY
) WITHOUT ROWID;

-- At most one row (id = 1): the token the app also keeps inside the system's
-- index. When the two differ (the index was lost, or belongs to another
-- store), the app empties the index and starts over.
CREATE TABLE system_search (
    id    INTEGER PRIMARY KEY CHECK (id = 1),
    token TEXT NOT NULL
);
