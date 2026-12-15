-- Whether a draft is sent with the account's signature, as chosen for that
-- message where the core is the one to add it (after a forward's quoted
-- original). NULL: no choice was made and the account's settings decide;
-- 1: the person added the signature; 0: the person left it out.
ALTER TABLE draft ADD COLUMN adds_signature INTEGER;
