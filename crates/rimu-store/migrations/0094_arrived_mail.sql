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
