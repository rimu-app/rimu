-- Whether it was looked at if a message is encrypted. What the store writes
-- about a new message says so with it. For the messages stored until now a
-- missing mark means nothing: it was set after the message was stored, and
-- could get lost in between. The core looks at each of them once; until then
-- they count as encrypted where that is the safe answer.
ALTER TABLE message ADD COLUMN encryption_known INTEGER NOT NULL DEFAULT 0;
UPDATE message SET encryption_known = 1 WHERE encrypted = 1;
CREATE INDEX message_encryption_unknown ON message (id) WHERE encryption_known = 0;
