-- A folder that is renamed on the server is another one here. So that a later
-- move of the message out of it still counts for an undo that was given up
-- (`lost_undos.rs`), the undo keeps what tells whether it is the same copy, from
-- when the folder it was to be moved back from is deleted here.

-- The highest mailbox id when the undo was given up: a renamed folder has a higher one.
ALTER TABLE lost_undo ADD COLUMN newest_mailbox INTEGER NOT NULL DEFAULT 0;
-- The UIDVALIDITY of the deleted folder, if no other one of the account has it,
-- and the UIDs the message had in it, a JSON array.
ALTER TABLE lost_undo ADD COLUMN source_uidvalidity INTEGER;
ALTER TABLE lost_undo ADD COLUMN source_uids TEXT NOT NULL DEFAULT '[]';
-- 1 if the message was in no other mailbox.
ALTER TABLE lost_undo ADD COLUMN source_was_only INTEGER NOT NULL DEFAULT 0;
UPDATE lost_undo SET newest_mailbox = (SELECT id FROM mailbox_id_floor WHERE one = 1);
