-- Signing outgoing mail, after review. A draft that is a message taken
-- back out of the Outbox remembers the signature the core had put after
-- its quoted original (the block as written, '-- ' line first), or ''
-- when it had put none. NULL for every other draft, for one cancelled
-- before this column existed, and again as soon as the draft is changed.
-- Undo of Cancel builds the message with this, not with the signature
-- the account has by then.
ALTER TABLE draft ADD COLUMN cancelled_footer TEXT;
