-- Whether a message was answered or forwarded from here ("Answered and
-- forwarded marks" in docs/architecture.md). The bits are those of
-- mailbox_message.flags: 4 answered, 32 forwarded.
--
-- sent_marks is what was sent from this app. The server's flags are kept per
-- copy as always; this stays when a server has no such flag, refuses it, or
-- numbers its messages anew. marks_waiting holds the marks no server copy was
-- told yet (the message was being moved, say).
ALTER TABLE message ADD COLUMN sent_marks INTEGER NOT NULL DEFAULT 0;
ALTER TABLE message ADD COLUMN marks_waiting INTEGER NOT NULL DEFAULT 0;
CREATE INDEX message_marks_waiting ON message (account_id) WHERE marks_waiting != 0;

-- The message an outgoing one answers or forwards, and the mark it gets once
-- the outgoing one was really sent: 'answered' or 'forwarded', NULL for none.
ALTER TABLE outbox ADD COLUMN original_id INTEGER REFERENCES message(id) ON DELETE SET NULL;
ALTER TABLE outbox ADD COLUMN original_mark TEXT;

-- The forwarded keyword was not read until now: without a stored MODSEQ the
-- next sync reads the flags of every mailbox once, also of unchanged ones.
UPDATE mailbox SET highestmodseq = NULL;
