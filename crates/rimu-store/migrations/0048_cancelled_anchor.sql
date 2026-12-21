-- Signing outgoing mail, after review. A draft that is a message taken
-- back out of the Outbox remembers the conversation that message was
-- queued in: the Message-ID it was anchored to. The message it answers
-- or forwards may be gone from the store by then, so the draft's own
-- links cannot say. NULL for every other draft, and again as soon as
-- the draft is changed or its forward link is set to something else.
-- Undo of Cancel queues the message in this conversation when the
-- draft's links give none.
ALTER TABLE draft ADD COLUMN cancelled_anchor TEXT;
