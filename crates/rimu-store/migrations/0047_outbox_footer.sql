-- Signing outgoing mail, after review. A queued message remembers the
-- signature the core put after its quoted original when it built it: the
-- block as written ('-- ' line first), or '' when it put none there.
-- NULL for a message queued before this column existed, whose signature
-- is looked for in the message itself. Cancel cuts exactly this off
-- again, however the message's HTML was rendered and however long its
-- quoted text is.
ALTER TABLE outbox ADD COLUMN footer TEXT;
