-- A random key (hex) for every draft and every message in the outbox, which
-- never changes: not when a draft is edited, loses its account or gets
-- another one, nor when a recovery puts it into a new database. Backups have
-- it too, so a recovery knows which row of a backup is which, however equal
-- two of them are.
ALTER TABLE draft ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE draft SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX draft_by_key ON draft (key) WHERE key != '';
ALTER TABLE left_draft ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE left_draft SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX left_draft_by_key ON left_draft (key) WHERE key != '';
ALTER TABLE outbox ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE outbox SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX outbox_by_key ON outbox (key) WHERE key != '';

-- Whatever writes a row, it has a key; one that is given stays.
CREATE TRIGGER draft_gets_key AFTER INSERT ON draft WHEN NEW.key = '' BEGIN
    UPDATE draft SET key = lower(hex(randomblob(16))) WHERE id = NEW.id;
END;
CREATE TRIGGER left_draft_gets_key AFTER INSERT ON left_draft WHEN NEW.key = '' BEGIN
    UPDATE left_draft SET key = lower(hex(randomblob(16))) WHERE id = NEW.id;
END;
CREATE TRIGGER outbox_gets_key AFTER INSERT ON outbox WHEN NEW.key = '' BEGIN
    UPDATE outbox SET key = lower(hex(randomblob(16))) WHERE id = NEW.id;
END;

-- A draft that a sync dropped comes back under its key as under its id.
ALTER TABLE draft_dropped ADD COLUMN key TEXT NOT NULL DEFAULT '';
