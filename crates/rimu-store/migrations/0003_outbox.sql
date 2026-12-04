-- Outgoing mail. The raw message sits in the blob store under content_hash.

ALTER TABLE account ADD COLUMN smtp_host TEXT;
ALTER TABLE account ADD COLUMN smtp_port INTEGER;

CREATE TABLE outbox (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id   INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    content_hash BLOB NOT NULL,
    mail_from    TEXT NOT NULL,
    -- Envelope recipients (To, Cc and Bcc), one address per line.
    rcpt_to      TEXT NOT NULL,
    subject      TEXT NOT NULL DEFAULT '',
    -- queued: waiting to be sent. sent: delivered to the SMTP server, still
    -- to be copied into the Sent mailbox. failed: refused for good.
    state        TEXT NOT NULL DEFAULT 'queued',
    -- Unix seconds before which the message is not sent (undo send).
    not_before   INTEGER NOT NULL,
    attempts     INTEGER NOT NULL DEFAULT 0,
    last_error   TEXT
);
CREATE INDEX outbox_by_account ON outbox (account_id, state);
