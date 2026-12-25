-- Gmail takes a label off through a copy in another mailbox. Which one that
-- was (or is to be): giving the label back goes through the same copy.
ALTER TABLE action ADD COLUMN via_mailbox_id INTEGER;
ALTER TABLE action ADD COLUMN via_uid INTEGER;
ALTER TABLE action ADD COLUMN via_uidvalidity INTEGER;
-- The numbering `original_uid` belongs to, on an opposite that waits. With
-- both the message a refused move left in place is told from another copy in
-- the same mailbox, so how far that was known is of no use any more.
ALTER TABLE action ADD COLUMN original_uidvalidity INTEGER;
UPDATE action SET original_uidvalidity = (SELECT uidvalidity FROM mailbox WHERE id = action.dest_mailbox_id)
    WHERE original_uid IS NOT NULL;
ALTER TABLE action DROP COLUMN known_home_uid;
