-- Encrypted mail in the system's search (Spotlight on macOS): turning "Search
-- encrypted mail" off, or taking a key away, replaced the stored preview but
-- did not tell the system's index, which could go on showing what was
-- inside. Have it drop every encrypted message it was given; each waits
-- again and is listed with the preview stored now.
INSERT OR IGNORE INTO system_search_removed (message_id)
SELECT id FROM message WHERE encrypted = 1 AND system_search = 1;
UPDATE message SET system_search = 0 WHERE encrypted = 1 AND system_search = 1;
