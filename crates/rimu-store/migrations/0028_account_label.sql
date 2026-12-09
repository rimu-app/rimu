-- An account's label: the name the app shows for the account in its
-- sidebar, lists and pickers. It is kept apart from display_name, which is
-- the name written into the From header of sent mail. Empty means none: the
-- app then shows display_name, or the address when that is empty too, so an
-- account saved before this column looks as it did.
ALTER TABLE account ADD COLUMN label TEXT NOT NULL DEFAULT '';
