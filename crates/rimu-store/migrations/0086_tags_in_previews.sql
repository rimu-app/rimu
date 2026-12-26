-- Previews with HTML tags: some senders leave tags in the plain text of
-- their mail (`<link rel=stylesheet ...>`, `<br>`, `<details>`), and the
-- parser now leaves them out of the preview. The messages that may be meant
-- are put on the list of those to read again (`garbled_text`, migration 51);
-- the core reads each one from its file in the background, corrects its
-- preview, and queues it for the indexes (`Store::repair_garbled`). A preview
-- where the bracket is part of the text (`<https://example.com>`) is read
-- once and stays as it is.
INSERT OR IGNORE INTO garbled_text (message_id)
SELECT id FROM message WHERE preview GLOB '*<[!/A-Za-z]*';
