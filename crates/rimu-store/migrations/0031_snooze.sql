-- Conversations the user snoozed: left out of the Inbox until a time, then
-- put back at its top with a marker until opened. Local to this device;
-- nothing moves on the server. See "Snooze" in docs/architecture.md.
--
-- A row with returned_at NULL is snoozed. A row with returned_at set has
-- come back and keeps its marker until the conversation is opened or new
-- mail arrives in it; the row is deleted then.
CREATE TABLE snooze (
    -- The conversation. Threads are never renumbered in place (merged ones
    -- are handed over by the code that merges them) and their ids are never
    -- reused (AUTOINCREMENT), so a row goes with its thread.
    thread_id   INTEGER PRIMARY KEY REFERENCES thread(id) ON DELETE CASCADE,
    -- When it comes back, Unix seconds.
    until       INTEGER NOT NULL,
    -- When it came back, Unix seconds; NULL while snoozed.
    returned_at INTEGER
);
CREATE INDEX snooze_due ON snooze (until) WHERE returned_at IS NULL;
