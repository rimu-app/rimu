-- Signing outgoing mail. An account's choice ("Sign outgoing mail"): NULL
-- for off, 'smime' for the S/MIME certificate of the sending address,
-- 'pgp' for its OpenPGP key.
ALTER TABLE account ADD COLUMN sign_outgoing TEXT;
-- How a queued message is still to be signed before it is handed to the
-- server, decided when it was queued: NULL for not at all and for a
-- message that is signed already, else 'smime' or 'pgp'.
ALTER TABLE outbox ADD COLUMN sign TEXT;
