-- Which conversation an outgoing message belongs to, and its text for the
-- thread and the list while it waits. thread_anchor is the Message-ID of the
-- message it replies to (or the message it forwards); the thread is looked up
-- through thread_ref when read, so threads merged later still match. NULL for
-- mail that starts a conversation. preview is the start of its text.
ALTER TABLE outbox ADD COLUMN thread_anchor TEXT;
ALTER TABLE outbox ADD COLUMN preview TEXT NOT NULL DEFAULT '';
