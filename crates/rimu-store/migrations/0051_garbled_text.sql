-- Mail whose subject, sender's name, preview or file names were stored
-- garbled: Chinese, Japanese and Korean charsets (and code page 866) were
-- once read as UTF-8. The messages that may be meant are only listed here,
-- by how their stored text looks; the core reads each one again from its
-- file in the background, corrects its row and removes it from this table
-- (`Store::repair_garbled`). A message listed by mistake is read once and
-- left as it is.
CREATE TABLE garbled_text (
    message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE
) WITHOUT ROWID;

-- What such text holds, as one GLOB class:
--   65533          the replacement character, nearly always;
--   27             the escape character of ISO-2022-JP, which is plain ASCII;
--   256 to 1023,   the letters two bytes make when they happen to be valid
--   1120 to 2047   UTF-8 (extended Latin, Greek, Hebrew, Arabic ...).
-- Left out are the accented Latin letters below 256 and the Cyrillic ones
-- from 1024 to 1119: ordinary mail is full of them, and text garbled into
-- them alone is a rare one or two characters long.
INSERT INTO garbled_text (message_id)
SELECT id FROM message
WHERE subject GLOB '*[' || char(27, 65533, 256) || '-' || char(1023, 1120) || '-' || char(2047) || ']*'
   OR from_name GLOB '*[' || char(27, 65533, 256) || '-' || char(1023, 1120) || '-' || char(2047) || ']*'
   OR preview GLOB '*[' || char(27, 65533, 256) || '-' || char(1023, 1120) || '-' || char(2047) || ']*'
UNION
SELECT message_id FROM attachment
WHERE filename GLOB '*[' || char(27, 65533, 256) || '-' || char(1023, 1120) || '-' || char(2047) || ']*';
