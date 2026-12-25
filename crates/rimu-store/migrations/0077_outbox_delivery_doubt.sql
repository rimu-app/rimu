-- Whether the server may have an outgoing message without having said so.
-- Until now only the error text of the last attempt told, and the next
-- attempt replaced it. Set once, it stays whatever later attempts end with,
-- until the server accepts the message or the user takes it back.
ALTER TABLE outbox ADD COLUMN delivery_doubt INTEGER NOT NULL DEFAULT 0;
UPDATE outbox SET delivery_doubt = 1
WHERE state = 'sending' OR substr(last_error, 1, 52) = 'May have been delivered; check Sent before retrying.';
