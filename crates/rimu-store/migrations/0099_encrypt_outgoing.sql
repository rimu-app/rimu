-- Encrypting outgoing mail. How a queued message is to be encrypted when
-- it is handed to the server ('pgp' or 'smime'; NULL for one that goes
-- readable). Until then `content_hash` is the readable message, so it can
-- become a draft again; once the server has it, it is what was sent.
ALTER TABLE outbox ADD COLUMN encrypt TEXT;
-- Whether the writer closed the lock on a draft.
ALTER TABLE draft ADD COLUMN encrypts INTEGER NOT NULL DEFAULT 0;
ALTER TABLE left_draft ADD COLUMN encrypts INTEGER NOT NULL DEFAULT 0;
-- The date of the newest mail in which an address announced a key, or when
-- the user added the key's file, Unix seconds. NULL for a key from before
-- this was kept (`first_seen` stands in). `encrypted_at` is when a message
-- to the address was last encrypted to the key; NULL for never.
ALTER TABLE pgp_key_address ADD COLUMN announced_at INTEGER;
ALTER TABLE pgp_key_address ADD COLUMN encrypted_at INTEGER;
-- The certificates between this one and its root, for judging it without
-- the mail it came with: each as its length (four bytes, big-endian) and
-- its DER. NULL for one from before this was kept.
ALTER TABLE smime_certificate ADD COLUMN intermediates BLOB;
