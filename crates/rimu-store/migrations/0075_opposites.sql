-- The action an opposite reverses, by its id: a message may have several
-- copies, each with an action of its own on the way to the same mailbox. The
-- action may be gone by the time the opposite is sent; ids are not used again
-- (but for a refused flag change, see `change_back`).
ALTER TABLE action ADD COLUMN reverses INTEGER;
UPDATE action SET reverses =
        (SELECT max(a.id) FROM action a
         WHERE a.message_id = action.message_id AND a.dest_mailbox_id = action.mailbox_id
           AND a.kind IN ('move', 'add_label') AND a.id < action.id
           AND (action.original_uid IS NULL OR a.uid = action.original_uid)
           AND (action.dest_mailbox_id IS NULL OR a.mailbox_id = action.dest_mailbox_id))
    WHERE state = 'pending' AND uid = 0;
-- How far the destination was known before a noted copy was made: only a copy
-- with a higher UID can be that one.
ALTER TABLE copied_move ADD COLUMN known_uidvalidity INTEGER;
ALTER TABLE copied_move ADD COLUMN known_uid INTEGER;
