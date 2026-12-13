-- Senders whose new Inbox mail goes to Junk without a notification. Global:
-- a sender blocked once is blocked in every account.
CREATE TABLE blocked_sender (
    -- Trimmed, lower-cased e-mail address.
    email    TEXT PRIMARY KEY,
    -- When the sender was blocked, Unix seconds.
    added_at INTEGER NOT NULL
) WITHOUT ROWID;
