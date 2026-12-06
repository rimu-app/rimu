-- The UIDVALIDITY of the acted-on copy's mailbox when the action was queued:
-- the numbering its `uid` belongs to. An action is sent only while the server
-- still reports it. Actions queued before this (and while a mailbox had no
-- UIDVALIDITY stored) have NULL and are checked against the mailbox's stored
-- one instead.
ALTER TABLE action ADD COLUMN uidvalidity INTEGER;
