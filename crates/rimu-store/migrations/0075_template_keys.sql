-- A random key for every template (hex), which never changes: not when it is
-- renamed or edited, nor when it is removed and put back. Backups have it too.
-- Each of its files names it, so that either table alone says which files are
-- whose when the other is damaged.
ALTER TABLE template ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE template SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX template_by_key ON template (key) WHERE key != '';
ALTER TABLE template_file ADD COLUMN template_key TEXT NOT NULL DEFAULT '';
UPDATE template_file SET template_key = coalesce((SELECT key FROM template WHERE id = template_file.template_id), '');

-- The templates that were removed. Undo gives one its key back by its id,
-- which no other template gets, and a recovery without the list of templates
-- knows which of a backup's not to bring back. The key is empty once the
-- template is there again.
CREATE TABLE template_removed (
    id  INTEGER PRIMARY KEY,
    key TEXT NOT NULL
);
