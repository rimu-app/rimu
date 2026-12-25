-- Whether what the row says of the message's content (subject, preview, files)
-- is known to hold nothing that was read inside an encrypted message. While
-- encrypted mail is not searched, a row that is not known to is not shown.
ALTER TABLE message ADD COLUMN outside_only INTEGER NOT NULL DEFAULT 0;
-- Where the choice was never made, nothing from inside was ever stored. And
-- what was found not encrypted until now was not always read from the
-- message's own file: it is looked at once more.
UPDATE message SET
  outside_only = NOT EXISTS (SELECT 1 FROM setting WHERE name = 'search-encrypted-mail'),
  encryption_known = encrypted;
CREATE INDEX message_may_show_inside ON message (id) WHERE outside_only = 0;
