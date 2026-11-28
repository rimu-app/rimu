-- Gmail's own message id (X-GM-MSGID). The same message has the same id in
-- every label folder, so a copy can be recognised without downloading it.
ALTER TABLE message ADD COLUMN gm_msgid INTEGER;
CREATE INDEX message_by_gm_msgid ON message (account_id, gm_msgid) WHERE gm_msgid IS NOT NULL;
