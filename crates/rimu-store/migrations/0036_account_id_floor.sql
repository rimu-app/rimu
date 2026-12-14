-- Account ids are never issued twice. `account.id` is an INTEGER PRIMARY
-- KEY without AUTOINCREMENT, so SQLite gives a new row the highest id in
-- the table plus one: after the account with the highest id is removed, the
-- next account added would get its id, and anything still keyed by the old
-- id outside the store (the app's per-account settings, an open window or
-- tab, an undo offer, a notification's buttons, a sync pass still running)
-- would be inherited by an unrelated account. See "Account ids" in
-- docs/architecture.md.
--
-- The same counter as `mailbox_id_floor` (migration 0035), for the same
-- reason: adding AUTOINCREMENT would mean rebuilding `account`, and
-- dropping it inside the migration's transaction, with foreign keys on,
-- would cascade away every mailbox, message, outbox entry, draft and rule.
--
-- `account_id_floor.id` is the highest account id ever issued. The store
-- gives every new row `max(floor, max(id)) + 1` explicitly
-- (`accounts::next_account_id`). The trigger keeps the floor at the
-- highest id inserted and refuses a row whose id is not above it, so an
-- INSERT that forgets the explicit id fails loudly at the first reuse. An
-- upsert that only updates an existing row inserts nothing and fires
-- nothing.
CREATE TABLE account_id_floor (
    one INTEGER PRIMARY KEY CHECK (one = 1),
    id  INTEGER NOT NULL
);

INSERT INTO account_id_floor (one, id) SELECT 1, COALESCE(MAX(id), 0) FROM account;

CREATE TRIGGER account_id_issued AFTER INSERT ON account
BEGIN
    SELECT RAISE(ABORT, 'account id issued before')
    WHERE NEW.id <= (SELECT id FROM account_id_floor WHERE one = 1);
    UPDATE account_id_floor SET id = NEW.id WHERE one = 1;
END;
