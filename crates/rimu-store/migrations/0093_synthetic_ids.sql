-- One form for the ids of mail without a Message-ID. Such an id is
-- `<word>-<32 hex digits of the header's hash>@synthetic`, and versions had
-- different words: the same mail got another id after an update, and nothing
-- that names it by the old one (a snooze or draft of a backup, the References
-- of a reply) found it. The condition below is `synthetic_id_tail` in
-- rimu-model. Hardly any row matches, so the ids are collected once, from the
-- indexes, and everything else is looked up by them.
CREATE TEMP TABLE same_id (
    was TEXT PRIMARY KEY,
    now TEXT NOT NULL
) WITHOUT ROWID;
INSERT OR IGNORE INTO same_id (was, now)
SELECT id, 'rimu-' || substr(id, -42) FROM (
    SELECT message_id AS id FROM message
    UNION ALL SELECT ref FROM thread_ref
    UNION ALL SELECT message_id FROM draft
    UNION ALL SELECT cancelled_anchor FROM draft
    UNION ALL SELECT message_id FROM draft_copy
    UNION ALL SELECT message_id FROM draft_tombstone
    UNION ALL SELECT thread_anchor FROM outbox
    UNION ALL SELECT message_id FROM waiting_snooze_message
    UNION ALL SELECT message_id FROM waiting_draft_link
    UNION ALL SELECT message_id FROM kept_file
)
WHERE id GLOB '?*-????????????????????????????????@synthetic'
  AND substr(id, 1, length(id) - 43) NOT GLOB '*[^a-z]*'
  AND substr(id, -42, 32) NOT GLOB '*[^0-9a-f]*'
  AND substr(id, 1, 5) <> 'rimu-';

-- A conversation may be known by both forms of an id, as two: what a reply
-- that arrives does with two conversations it names (src/threading.rs) is
-- done here. They become the oldest, also through a third they share an id
-- with, and take a snooze along.
CREATE TEMP TABLE joined_thread (
    gone INTEGER PRIMARY KEY,
    kept INTEGER NOT NULL
);
INSERT INTO joined_thread (gone, kept)
WITH RECURSIVE
    known (account_id, id, thread_id) AS MATERIALIZED (
        SELECT r.account_id, s.now, r.thread_id
        FROM account a CROSS JOIN same_id s CROSS JOIN thread_ref r
        WHERE r.account_id = a.id AND r.ref IN (s.was, s.now)
    ),
    linked (thread_id, other) AS MATERIALIZED (
        SELECT DISTINCT k.thread_id, o.thread_id
        FROM known k JOIN known o ON o.account_id = k.account_id AND o.id = k.id
        WHERE o.thread_id <> k.thread_id
    ),
    reached (thread_id, other) AS (
        SELECT thread_id, other FROM linked
        UNION
        SELECT r.thread_id, l.other FROM reached r JOIN linked l ON l.thread_id = r.other
    )
SELECT thread_id, min(other) FROM reached GROUP BY thread_id HAVING min(other) < thread_id;
UPDATE message SET thread_id = (SELECT kept FROM joined_thread WHERE gone = thread_id)
    WHERE thread_id IN (SELECT gone FROM joined_thread);
UPDATE thread_ref SET thread_id = (SELECT kept FROM joined_thread WHERE gone = thread_id)
    WHERE thread_id IN (SELECT gone FROM joined_thread);
UPDATE OR IGNORE snooze SET thread_id = (SELECT kept FROM joined_thread WHERE gone = thread_id)
    WHERE thread_id IN (SELECT gone FROM joined_thread);
DELETE FROM snooze WHERE thread_id IN (SELECT gone FROM joined_thread);
DELETE FROM thread WHERE id IN (SELECT gone FROM joined_thread);

-- Two drafts with one id would replace each other on the server. One that
-- would get the id of another becomes a message of its own, with the copies
-- it has there (`separate_draft` in src/draft_copies.rs).
CREATE TEMP TABLE parted_draft (
    id    INTEGER PRIMARY KEY,
    fresh TEXT NOT NULL
);
INSERT INTO parted_draft (id, fresh)
SELECT d.id, 'rimu-draft-' || lower(hex(randomblob(12))) || '@' || substr(a.email, instr(a.email, '@') + 1)
FROM draft d JOIN same_id s ON s.was = d.message_id JOIN account a ON a.id = d.account_id
WHERE EXISTS (SELECT 1 FROM draft o LEFT JOIN same_id t ON t.was = o.message_id
              WHERE o.account_id = d.account_id AND (o.message_id = s.now OR (t.now = s.now AND o.id < d.id)));
UPDATE draft_copy SET message_id = p.fresh
    FROM parted_draft p JOIN draft d ON d.id = p.id
    WHERE draft_copy.account_id = d.account_id AND draft_copy.message_id = d.message_id;
UPDATE draft SET message_id = p.fresh, dirty = 1 FROM parted_draft p WHERE p.id = draft.id;

UPDATE message SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE id IN (SELECT m.id FROM account a CROSS JOIN same_id s CROSS JOIN message m
                 WHERE m.account_id = a.id AND m.message_id = s.was);
UPDATE OR REPLACE thread_ref SET ref = (SELECT now FROM same_id WHERE was = ref)
    WHERE (account_id, ref) IN (SELECT a.id, s.was FROM account a CROSS JOIN same_id s);
UPDATE draft SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);
UPDATE draft SET cancelled_anchor = (SELECT now FROM same_id WHERE was = cancelled_anchor)
    WHERE cancelled_anchor IN (SELECT was FROM same_id);
UPDATE draft_copy SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);
UPDATE OR REPLACE draft_tombstone SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);
-- A removal that waited for one draft must not take another off the server.
DELETE FROM draft_tombstone
    WHERE message_id IN (SELECT now FROM same_id)
      AND EXISTS (SELECT 1 FROM draft d
                  WHERE d.account_id = draft_tombstone.account_id AND d.message_id = draft_tombstone.message_id);
UPDATE outbox SET thread_anchor = (SELECT now FROM same_id WHERE was = thread_anchor)
    WHERE thread_anchor IN (SELECT was FROM same_id);
UPDATE OR REPLACE waiting_snooze_message SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);
UPDATE waiting_draft_link SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);
UPDATE kept_file SET message_id = (SELECT now FROM same_id WHERE was = message_id)
    WHERE message_id IN (SELECT was FROM same_id);

DROP TABLE same_id;
DROP TABLE joined_thread;
DROP TABLE parted_draft;
