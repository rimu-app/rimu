-- What the first whole reading of its destination after the server's answer
-- showed of the copy a move or an added label made (`Finding`): 0 nobody
-- looked yet, 1 it is `new_uid`, 2 there is none, 3 no telling, as there are
-- several or one that it may have been is gone. It is not searched again:
-- later copies are somebody else's. On an opposite that waits for the copy it
-- says the same of the action it reverses.
ALTER TABLE action ADD COLUMN made INTEGER NOT NULL DEFAULT 0;
UPDATE action SET made = CASE WHEN new_uid IS NOT NULL THEN 1 ELSE 3 END
    WHERE (state = 'done' AND kind IN ('move', 'add_label')
           AND (new_uid IS NOT NULL
                OR EXISTS (SELECT 1 FROM mailbox b WHERE b.id = action.dest_mailbox_id AND b.read_at > action.answered_at)))
       OR (state = 'pending' AND uid = 0
           AND (new_uid IS NOT NULL
                OR (EXISTS (SELECT 1 FROM mailbox b WHERE b.id = action.mailbox_id AND b.read_at > action.answered_at)
                    AND NOT EXISTS (SELECT 1 FROM action a WHERE a.id = action.reverses AND a.state = 'pending'))));

-- The UIDNEXT of the destination when the action was first sent, NULL when it
-- was not known: the copy has that UID or a higher one. A UID from there on that
-- is not in use any more may have been the copy.
ALTER TABLE action ADD COLUMN known_uidnext INTEGER;

-- A copy that may be the one is gone before anybody read the whole mailbox.
-- One that another action is known to have made is not: the server named it, or
-- it was found, or the opposite of that action has it by now.
CREATE TRIGGER made_copy_went AFTER DELETE ON mailbox_message WHEN OLD.uid > 0
BEGIN
    UPDATE action SET made = 3
        WHERE message_id = OLD.message_id AND made = 0 AND OLD.uid > coalesce(known_uid, 0)
          AND ((dest_mailbox_id = OLD.mailbox_id AND kind IN ('move', 'add_label') AND (state = 'done' OR claimed > 0))
               OR (mailbox_id = OLD.mailbox_id AND uid = 0 AND state = 'pending'))
          AND NOT EXISTS (SELECT 1 FROM action o
                          WHERE o.message_id = OLD.message_id AND o.id != action.id
                            AND ((o.new_uid = OLD.uid AND o.made = 1
                                  AND (o.dest_mailbox_id = OLD.mailbox_id
                                       OR (o.mailbox_id = OLD.mailbox_id AND o.uid = 0)))
                                 OR (o.reverses IS NOT NULL AND o.mailbox_id = OLD.mailbox_id AND o.uid = OLD.uid)));
END;
