-- Senders the user asked to stop mailing them (one-click or by e-mail).
-- Global: one request covers every account.
CREATE TABLE unsubscribe_request (
    -- Trimmed, lower-cased e-mail address of the sender.
    email    TEXT PRIMARY KEY,
    -- When the request was made, Unix seconds.
    added_at INTEGER NOT NULL
) WITHOUT ROWID;
