-- User actions on many messages at once ("mark all as read"): one row here,
-- which is what the app shows, cancels and undoes, and one `action` row per
-- copy, which keeps what undo and a refusal need. The sync engine sends the
-- rows of a batch together, hundreds of UIDs in one command. See "Actions on
-- many messages" in docs/architecture.md.
CREATE TABLE action_batch (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    -- What it does, by name (`BatchKind`).
    kind       TEXT NOT NULL,
    -- When it was queued, Unix seconds.
    created_at INTEGER NOT NULL,
    -- Copies queued, less those undone since.
    total      INTEGER NOT NULL DEFAULT 0,
    -- Copies whose change was rolled back, and why the last ones were.
    refused    INTEGER NOT NULL DEFAULT 0,
    last_error TEXT
);

-- The batch an action belongs to; NULL for an action on one message, and for
-- every action queued before this.
ALTER TABLE action ADD COLUMN batch_id INTEGER REFERENCES action_batch(id) ON DELETE SET NULL;
-- 1 from right before the commands for a batch's action are sent: from then
-- on it cannot be taken back, because the server may have carried it out.
-- Back to 0 only when the server said that it did not.
ALTER TABLE action ADD COLUMN claimed INTEGER NOT NULL DEFAULT 0;

CREATE INDEX action_by_batch ON action (batch_id) WHERE batch_id IS NOT NULL;
-- With many actions waiting, "is an earlier change to this message waiting"
-- and a deleted message's cascade must not read them all.
CREATE INDEX action_by_message ON action (message_id);
