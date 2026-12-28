-- Versions of invitations are kept under the sender's mailbox
-- (`rimu_model::mailbox_key`). They were kept under the address in lower
-- case, which can be another mailbox: the stored invitations are read once
-- more. The old versions stay, since their mail may be gone.
DELETE FROM setting WHERE name = 'invite_versions_noted';
