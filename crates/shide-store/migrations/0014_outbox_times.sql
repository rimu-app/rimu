-- When an outgoing message was queued and when it was last tried, Unix
-- seconds (for the Outbox list). Entries queued before this exist with 0.
ALTER TABLE outbox ADD COLUMN queued_at INTEGER NOT NULL DEFAULT 0;
ALTER TABLE outbox ADD COLUMN last_attempt INTEGER;
