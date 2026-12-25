-- An undo of a move or of an added label that an earlier version queued on a
-- copy it had found has that copy's UID by now, and nothing tells whether the
-- server had named it. Such an undo waits for a named copy again, which never
-- comes: the next pass gives it up and counts it as refused. The copy is listed
-- where it is meanwhile, and what is known of leftover copies of the message
-- waits for the next reading. What the user queued reverses nothing and stays.
INSERT OR IGNORE INTO mailbox_message (mailbox_id, uid, message_id, flags, date)
    SELECT a.mailbox_id, a.uid, a.message_id, a.prev_flags, m.date
    FROM action a JOIN message m ON m.id = a.message_id JOIN mailbox b ON b.id = a.mailbox_id
    WHERE a.state = 'pending' AND a.reverses IS NOT NULL AND a.uid > 0 AND a.kind IN ('move', 'remove_label')
      AND (a.uidvalidity IS NULL OR b.uidvalidity IS NULL OR a.uidvalidity = b.uidvalidity);
UPDATE reading_clock SET tick = tick + 1;
UPDATE copied_move SET answered_at = (SELECT tick FROM reading_clock)
    WHERE message_id IN (SELECT message_id FROM action
                         WHERE state = 'pending' AND reverses IS NOT NULL AND uid > 0 AND kind IN ('move', 'remove_label'));
UPDATE action SET uid = 0, claimed = 0, refused_since = NULL, new_uid = NULL, new_uidvalidity = NULL
    WHERE state = 'pending' AND reverses IS NOT NULL AND uid > 0 AND kind IN ('move', 'remove_label');
