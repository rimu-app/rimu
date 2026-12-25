-- 1 for a draft whose server copies were made before `draft_copy` kept them
-- (migration 0052) and are not known one by one. Only for such a draft does
-- "no copies recorded" mean that everything under its Message-ID is its own.
-- Which of the drafts here now those are was not written down, so every one
-- without a recorded copy counts; for one never uploaded it changes nothing.
ALTER TABLE draft ADD COLUMN copies_unrecorded INTEGER NOT NULL DEFAULT 0;
UPDATE draft SET copies_unrecorded = 1
WHERE NOT EXISTS (SELECT 1 FROM draft_copy c
                  WHERE c.account_id = draft.account_id AND c.message_id = draft.message_id);

-- The same, taken over from the draft when it is sent or discarded.
ALTER TABLE draft_tombstone ADD COLUMN copies_unrecorded INTEGER NOT NULL DEFAULT 0;
UPDATE draft_tombstone SET copies_unrecorded = 1
WHERE NOT EXISTS (SELECT 1 FROM draft_copy c
                  WHERE c.account_id = draft_tombstone.account_id AND c.message_id = draft_tombstone.message_id);
