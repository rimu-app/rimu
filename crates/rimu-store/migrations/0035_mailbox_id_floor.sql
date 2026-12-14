-- Mailbox ids are never issued twice. `mailbox.id` is an INTEGER PRIMARY
-- KEY without AUTOINCREMENT, so SQLite gives a new row the highest id in
-- the table plus one: after the folder with the highest id is deleted, the
-- next folder made or listed would get its id, and anything the app still
-- holds by the old id (an open tab, a selection, an undo offer, a done
-- action) would point at an unrelated folder. See "Folder management" in
-- docs/architecture.md.
--
-- Why a counter and not AUTOINCREMENT: adding AUTOINCREMENT means
-- rebuilding the table (create a copy, move the rows, drop the old one,
-- rename). Migrations run inside a transaction with foreign keys on, where
-- `PRAGMA foreign_keys` cannot be turned off, and dropping `mailbox` would
-- then run its BEFORE DELETE trigger and the ON DELETE CASCADE / SET NULL of
-- `mailbox_message`, `mailbox_count`, `action`, `rule_action` and the
-- others: every copy and queued action gone and every rule's target cleared.
-- No earlier migration rebuilt a table, and a rebuild would also have to
-- recreate the triggers and indexes exactly. The counter below leaves every
-- row, trigger and index as it is and costs one row: the migration reads
-- one MAX over the primary key and touches nothing else.
--
-- `mailbox_id_floor.id` is the highest mailbox id ever issued. The store
-- gives every new row `max(floor, max(id)) + 1` explicitly
-- (`accounts::next_mailbox_id`), inside the transaction that inserts it.
-- The trigger keeps the floor at the highest id inserted and refuses a row
-- whose id is not above it, so an INSERT that forgets the explicit id fails
-- loudly at the first reuse instead of reusing quietly. An upsert that only
-- updates an existing row inserts nothing and fires nothing.
CREATE TABLE mailbox_id_floor (
    one INTEGER PRIMARY KEY CHECK (one = 1),
    id  INTEGER NOT NULL
);

INSERT INTO mailbox_id_floor (one, id) SELECT 1, COALESCE(MAX(id), 0) FROM mailbox;

CREATE TRIGGER mailbox_id_issued AFTER INSERT ON mailbox
BEGIN
    SELECT RAISE(ABORT, 'mailbox id issued before')
    WHERE NEW.id <= (SELECT id FROM mailbox_id_floor WHERE one = 1);
    UPDATE mailbox_id_floor SET id = NEW.id WHERE one = 1;
END;
