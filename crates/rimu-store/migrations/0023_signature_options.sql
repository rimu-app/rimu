-- Per-account choices for the signature: which kinds of mail get it, and
-- where it goes in a reply or forward (0: right after the user's text,
-- 1: at the very end, after the quoted or forwarded mail). The defaults are
-- what the app did before the choices existed.
ALTER TABLE account ADD COLUMN signature_on_new INTEGER NOT NULL DEFAULT 1;
ALTER TABLE account ADD COLUMN signature_on_replies INTEGER NOT NULL DEFAULT 1;
ALTER TABLE account ADD COLUMN signature_on_forwards INTEGER NOT NULL DEFAULT 1;
ALTER TABLE account ADD COLUMN signature_at_end INTEGER NOT NULL DEFAULT 0;
