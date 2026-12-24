-- Text recognized in pictures and scanned PDFs, and the attachments that wait
-- for it. The recognition is slow and done in the background, see "Text in
-- scans" in docs/architecture.md.

-- One row per file, however many messages have it attached.
CREATE TABLE recognized_text (
    id       INTEGER PRIMARY KEY,
    -- BLAKE3 of the decoded file.
    hash     BLOB NOT NULL UNIQUE,
    -- How often the file was handed to the recognizer without an answer,
    -- counted before it is handed over: a file that ends the app counts too.
    attempts INTEGER NOT NULL DEFAULT 0,
    -- 1 once the file is settled: read, without text, or given up.
    done     INTEGER NOT NULL DEFAULT 0,
    text     TEXT NOT NULL DEFAULT ''
);

-- The attachments that may be scans. A row goes with its attachment, so
-- nothing recognized outlives the message, or the right to keep its content.
CREATE TABLE scan (
    message_id INTEGER NOT NULL,
    ord        INTEGER NOT NULL,
    -- The message's date, for taking the newest first.
    date       INTEGER,
    -- 1 for a PDF of which nobody has seen yet whether it has text itself.
    check_text INTEGER NOT NULL DEFAULT 0,
    -- 1 once it was handed to the recognizer: it goes behind the others then.
    started    INTEGER NOT NULL DEFAULT 0,
    -- 1 once nothing is left to do for it.
    done       INTEGER NOT NULL DEFAULT 0,
    -- The file's text; NULL while the file was not read, and for one that
    -- turned out not to be a scan.
    text_id    INTEGER REFERENCES recognized_text (id),
    PRIMARY KEY (message_id, ord),
    FOREIGN KEY (message_id, ord) REFERENCES attachment (message_id, ord) ON DELETE CASCADE
) WITHOUT ROWID;
CREATE INDEX scan_waiting ON scan (started, date DESC, message_id DESC, ord) WHERE done = 0;
CREATE INDEX scan_by_text ON scan (text_id) WHERE text_id IS NOT NULL;

-- A file's text goes with the last attachment that has it.
CREATE TRIGGER recognized_text_unused AFTER DELETE ON scan WHEN OLD.text_id IS NOT NULL
BEGIN
    DELETE FROM recognized_text
    WHERE id = OLD.text_id AND NOT EXISTS (SELECT 1 FROM scan WHERE text_id = OLD.text_id);
END;

-- For telling pictures of signatures: the same one is in many conversations.
CREATE INDEX attachment_inline_by_size ON attachment (size, mime) WHERE inline = 1 OR content_id IS NOT NULL;

-- Mail stored before: the first 20 attachments of a message that may be
-- scans by type and size (`scan_kind` and `scan_size_fits` in rimu-extract,
-- which look again when an attachment's turn comes). No file is read here.
INSERT INTO scan (message_id, ord, date, check_text)
SELECT message_id, ord, date, is_pdf
FROM (SELECT c.*, m.date, row_number() OVER (PARTITION BY c.message_id ORDER BY c.ord) AS place
      FROM (SELECT message_id, ord, size,
                   mime IN ('application/pdf', 'application/x-pdf') OR name LIKE '%.pdf' AS is_pdf,
                   mime IN ('image/jpeg', 'image/jpg', 'image/pjpeg', 'image/png', 'image/x-png', 'image/gif',
                            'image/webp', 'image/tiff', 'image/tif', 'image/x-tiff', 'image/heic', 'image/heif',
                            'image/bmp', 'image/x-bmp', 'image/x-ms-bmp')
                   OR name LIKE '%.jpg' OR name LIKE '%.jpeg' OR name LIKE '%.png' OR name LIKE '%.gif'
                   OR name LIKE '%.webp' OR name LIKE '%.tif' OR name LIKE '%.tiff' OR name LIKE '%.heic'
                   OR name LIKE '%.heif' OR name LIKE '%.bmp' AS is_picture
            FROM (SELECT message_id, ord, size, mime, coalesce(filename, '') AS name FROM attachment)) c
      JOIN message m ON m.id = c.message_id
      WHERE (c.is_pdf AND c.size BETWEEN 1 AND 31457280) OR (c.is_picture AND c.size BETWEEN 10240 AND 31457280))
WHERE place <= 20;

-- Files whose text is read since this version: legacy Office, iWork and zip.
-- The messages that have one are indexed again.
UPDATE message SET indexed = 0
WHERE indexed <> 0 AND id IN (
    SELECT message_id FROM attachment
    WHERE mime IN ('application/msword', 'application/vnd.ms-excel', 'application/x-msexcel',
                   'application/vnd.ms-powerpoint', 'application/x-mspowerpoint', 'application/vnd.apple.pages',
                   'application/vnd.apple.numbers', 'application/vnd.apple.keynote',
                   'application/x-iwork-pages-sffpages', 'application/x-iwork-numbers-sffnumbers',
                   'application/x-iwork-keynote-sffkey', 'application/zip', 'application/x-zip',
                   'application/x-zip-compressed', 'multipart/x-zip')
       OR filename LIKE '%.doc' OR filename LIKE '%.dot' OR filename LIKE '%.xls' OR filename LIKE '%.xlt'
       OR filename LIKE '%.ppt' OR filename LIKE '%.pps' OR filename LIKE '%.pot' OR filename LIKE '%.pages'
       OR filename LIKE '%.numbers' OR filename LIKE '%.key' OR filename LIKE '%.zip');
