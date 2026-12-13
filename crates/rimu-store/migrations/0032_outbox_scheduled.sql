-- 1 for an outgoing message the user scheduled for a time of their choice
-- ("Send Later"), 0 for one that only waits out its undo-send delay. Cleared
-- when the message is claimed for sending, made due by "Send now" or retried.
ALTER TABLE outbox ADD COLUMN scheduled INTEGER NOT NULL DEFAULT 0;
-- 1 for a message whose Date header is set again when it is handed to the
-- server: every message queued with "Send Later", whenever it goes (at its
-- time, earlier with "Send now", or later because the app was closed).
-- Unlike `scheduled` it is never cleared, so a retry dates it again.
ALTER TABLE outbox ADD COLUMN date_on_send INTEGER NOT NULL DEFAULT 0;
