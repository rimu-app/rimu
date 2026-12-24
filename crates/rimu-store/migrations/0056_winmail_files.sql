-- Mail listed with a winmail.dat file: Outlook and Exchange can wrap the
-- attachments and the body of a message in it (TNEF), and the parser now
-- lists what is inside instead. The messages are put on the list of those
-- to read again (`garbled_text`, migration 51); the core reads each one from
-- its file in the background, corrects its row, attachments and preview, and
-- queues it for the indexes (`Store::repair_garbled`). One whose winmail.dat
-- cannot be read stays as it is.
INSERT OR IGNORE INTO garbled_text (message_id)
SELECT message_id FROM attachment
WHERE lower(mime) IN ('application/ms-tnef', 'application/vnd.ms-tnef')
   OR lower(trim(filename)) = 'winmail.dat';
