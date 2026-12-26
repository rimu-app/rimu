-- The later actions of the user that settle what an undo was about, by their
-- ids, a JSON array: of an undo that was given up, and of one that is queued
-- (`lost_undos.rs`). The rows of these actions may be gone by the time the undo
-- is judged. A store that was used with a development build may have a column
-- `settled_by` for the same; nothing reads it.
ALTER TABLE lost_undo ADD COLUMN settling_actions TEXT NOT NULL DEFAULT '[]';
ALTER TABLE action ADD COLUMN settling_actions TEXT NOT NULL DEFAULT '[]';
CREATE TEMP TABLE undo_aim AS
SELECT 'lost_undo' AS place, id, action_id AS since, message_id, source_mailbox_id AS source,
       target_mailbox_id AS target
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
UPDATE lost_undo SET settling_actions = s.actions FROM undo_settled s
WHERE s.place = 'lost_undo' AND s.id = lost_undo.id;
UPDATE action SET settling_actions = s.actions FROM undo_settled s WHERE s.place = 'action' AND s.id = action.id;
DROP TABLE undo_settled;
DROP TABLE undo_aim;
