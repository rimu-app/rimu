-- A random key (hex) for every snoozed conversation, which stays while it is
-- snoozed, also when it gets another time or waits for its mail after a
-- recovery. Backups have it too: a snooze is known there by its messages, and
-- a damaged database may only have its row, which says nothing of them.
ALTER TABLE snooze ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE snooze SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX snooze_by_key ON snooze (key) WHERE key != '';
ALTER TABLE waiting_snooze ADD COLUMN key TEXT NOT NULL DEFAULT '';
UPDATE waiting_snooze SET key = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX waiting_snooze_by_key ON waiting_snooze (key) WHERE key != '';

-- Whatever writes a row, it has a key; one that is given stays.
CREATE TRIGGER snooze_gets_key AFTER INSERT ON snooze WHEN NEW.key = '' BEGIN
    UPDATE snooze SET key = lower(hex(randomblob(16))) WHERE thread_id = NEW.thread_id;
END;
CREATE TRIGGER waiting_snooze_gets_key AFTER INSERT ON waiting_snooze WHEN NEW.key = '' BEGIN
    UPDATE waiting_snooze SET key = lower(hex(randomblob(16))) WHERE id = NEW.id;
END;
