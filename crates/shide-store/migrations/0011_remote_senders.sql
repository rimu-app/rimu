-- Senders whose remote content (images) always loads. Trackers stay blocked.
CREATE TABLE remote_sender (
    -- Lower-cased e-mail address.
    email    TEXT PRIMARY KEY,
    -- When the rule was added, Unix seconds.
    added_at INTEGER NOT NULL
) WITHOUT ROWID;
