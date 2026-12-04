-- The stored message a forward draft was started from in the reading pane,
-- so the draft can be reopened on that conversation. NULL for other drafts.
ALTER TABLE draft ADD COLUMN forward_of INTEGER REFERENCES message(id) ON DELETE SET NULL;
