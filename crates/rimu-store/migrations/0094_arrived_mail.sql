-- What a restore left waiting for a message is tied when that message is
-- stored (`message_stored` in src/waiting.rs). Where the two had different
-- forms of its id, that did not happen, and since 0093 made them one, a message
-- that is stored does not come again. So it is done here for all that
-- wait for a message their account has. A conversation that is snoozed
-- keeps its own time, and a draft a link it has. One that was moved since is
-- not snoozed any more. That one was unsnoozed is written down nowhere, so
-- such a conversation is snoozed again.
CREATE TEMP TABLE arrived_snooze (
    id     INTEGER PRIMARY KEY,
    thread INTEGER NOT NULL
);
INSERT OR IGNORE INTO arrived_snooze (id, thread)
SELECT s.id, m.thread_id
FROM waiting_snooze_message w
    CROSS JOIN waiting_snooze s ON s.id = w.snooze_id
    CROSS JOIN message m ON m.account_id = s.account_id AND m.message_id = w.message_id
ORDER BY m.id DESC;
INSERT OR IGNORE INTO snooze (thread_id, until, returned_at, key)
SELECT a.thread, s.until, s.returned_at, s.key
FROM arrived_snooze a JOIN waiting_snooze s ON s.id = a.id
WHERE NOT EXISTS (SELECT 1 FROM message m JOIN action moved ON moved.message_id = m.id
                  WHERE m.thread_id = a.thread AND moved.kind = 'move')
ORDER BY a.id;
DELETE FROM waiting_snooze_message WHERE snooze_id IN (SELECT id FROM arrived_snooze);
DELETE FROM waiting_snooze WHERE id IN (SELECT id FROM arrived_snooze);
DROP TABLE arrived_snooze;

-- A restored reply that is a forward by now, or the other way round, was made
-- that by the user and does not get its old link back.
DELETE FROM waiting_draft_link
WHERE NOT EXISTS (SELECT 1 FROM waiting_draft_link o
                  WHERE o.draft_id = waiting_draft_link.draft_id AND o.kind != waiting_draft_link.kind)
  AND EXISTS (SELECT 1 FROM draft d WHERE d.id = waiting_draft_link.draft_id
              AND CASE waiting_draft_link.kind
                  WHEN 'reply' THEN d.in_reply_to IS NULL AND d.forward_of IS NOT NULL
                  ELSE d.forward_of IS NULL AND d.in_reply_to IS NOT NULL END);
UPDATE draft SET in_reply_to = (SELECT m.id FROM waiting_draft_link w
                                    JOIN message m ON m.account_id = draft.account_id AND m.message_id = w.message_id
                                WHERE w.draft_id = draft.id AND w.kind = 'reply' ORDER BY m.id LIMIT 1)
    WHERE in_reply_to IS NULL AND id IN (SELECT draft_id FROM waiting_draft_link WHERE kind = 'reply');
UPDATE draft SET forward_of = (SELECT m.id FROM waiting_draft_link w
                                   JOIN message m ON m.account_id = draft.account_id AND m.message_id = w.message_id
                               WHERE w.draft_id = draft.id AND w.kind = 'forward' ORDER BY m.id LIMIT 1)
    WHERE forward_of IS NULL AND id IN (SELECT draft_id FROM waiting_draft_link WHERE kind = 'forward');

-- The later actions of the user that settle what an undo was about, by their
-- ids, a JSON array: of an undo that was given up, and of one that is queued
-- (`lost_undos.rs`). The rows of these actions may be gone by the time the undo
-- is judged.
ALTER TABLE lost_undo ADD COLUMN settled_by TEXT NOT NULL DEFAULT '[]';
ALTER TABLE action ADD COLUMN settled_by TEXT NOT NULL DEFAULT '[]';
CREATE TEMP TABLE undo_aim AS
SELECT 'lost_undo' AS place, id, action_id AS since, message_id, source_mailbox_id AS source, target_mailbox_id AS target
FROM lost_undo
UNION ALL
SELECT 'action', id, id, message_id, CASE kind WHEN 'move' THEN mailbox_id END,
       CASE kind WHEN 'remove_label' THEN mailbox_id ELSE dest_mailbox_id END
FROM action WHERE state = 'pending' AND reverses IS NOT NULL AND kind IN ('move', 'add_label', 'remove_label');
CREATE TEMP TABLE undo_settled AS
SELECT u.place, u.id, json_group_array(a.id) AS actions
FROM undo_aim u
    JOIN action a ON a.message_id = u.message_id AND a.id > u.since
    JOIN message m ON m.id = a.message_id
    LEFT JOIN mailbox d ON d.id = a.dest_mailbox_id
WHERE a.state = 'done' AND a.reverses IS NULL
  AND NOT EXISTS (SELECT 1 FROM action o WHERE o.message_id = a.message_id AND o.reverses = a.id AND o.state = 'done')
  AND CASE a.kind
      WHEN 'move' THEN a.mailbox_id IS u.source OR a.mailbox_id IS u.target OR a.dest_mailbox_id IS u.target
          OR (m.gm_msgid IS NOT NULL AND d.role IN ('trash', 'junk'))
      WHEN 'add_label' THEN a.dest_mailbox_id IS u.target
      WHEN 'remove_label' THEN a.mailbox_id IS u.target
      WHEN 'delete' THEN a.mailbox_id IS u.source OR a.mailbox_id IS u.target OR m.gm_msgid IS NOT NULL
      ELSE 0 END
GROUP BY u.place, u.id;
UPDATE lost_undo SET settled_by = s.actions FROM undo_settled s WHERE s.place = 'lost_undo' AND s.id = lost_undo.id;
UPDATE action SET settled_by = s.actions FROM undo_settled s WHERE s.place = 'action' AND s.id = action.id;
DROP TABLE undo_settled;
DROP TABLE undo_aim;
