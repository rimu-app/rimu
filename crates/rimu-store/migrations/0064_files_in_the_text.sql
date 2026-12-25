-- Files a mail program put into the text of a message (Apple Mail and the
-- iPhone do that with photos and documents): those marked inline that the
-- HTML does not show are attachments now, and photos among the texts, which
-- were not listed at all, are too. The messages that may have one are put on
-- the list of those to read again (`garbled_text`, migration 51): the core
-- reads each one from its file in the background and corrects its row and
-- attachments (`Store::repair_garbled`). One listed by mistake is read once
-- and left as it is.
INSERT OR IGNORE INTO garbled_text (message_id)
SELECT message_id FROM attachment WHERE inline = 1;

-- A photo that is not listed only shows in the size: base64 makes 100 bytes
-- of a file into 137, and a text is rarely longer than 20 000 bytes.
INSERT OR IGNORE INTO garbled_text (message_id)
SELECT m.id FROM message m
WHERE m.size > 20000
  AND m.size > 20000 + 1.4 * (SELECT coalesce(sum(a.size), 0) FROM attachment a WHERE a.message_id = m.id);
