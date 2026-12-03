-- Per-account signature, in Markdown. Empty means none.
ALTER TABLE account ADD COLUMN signature TEXT NOT NULL DEFAULT '';
