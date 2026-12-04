-- Keep actions for a while after the server applied them, so they can still
-- be undone by queueing the opposite action.
ALTER TABLE action ADD COLUMN state TEXT NOT NULL DEFAULT 'pending';
-- For a completed move: the UID the copy got in the destination, if known.
ALTER TABLE action ADD COLUMN new_uid INTEGER;
-- When the server applied the action, Unix seconds.
ALTER TABLE action ADD COLUMN done_at INTEGER;
