-- Versions of invitations are kept under the sender's mailbox
-- (`rimu_model::mailbox_key`). Those of a sender with a character outside
-- ASCII were kept in lower case: the stored invitations are read once more.
DELETE FROM setting WHERE name = 'invite_versions_noted'
    AND EXISTS (SELECT 1 FROM invite_version WHERE sender GLOB '*[^ -~]*');
