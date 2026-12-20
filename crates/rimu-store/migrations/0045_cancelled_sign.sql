-- Signing outgoing mail, after review. How a queued message was signed
-- when it was handed to the server ('smime' or 'pgp'; NULL while it is
-- not signed): `sign` is cleared then, and this keeps what the message
-- was queued to be.
ALTER TABLE outbox ADD COLUMN signed_as TEXT;
-- A draft that is a message taken back out of the Outbox (Cancel, Edit)
-- remembers how that message was to be signed: 'none', 'smime' or 'pgp'.
-- NULL for every other draft, and again as soon as the draft is changed.
-- Undo of Cancel queues the message with this, not with what the
-- account's setting and keys say by then.
ALTER TABLE draft ADD COLUMN cancelled_sign TEXT;
