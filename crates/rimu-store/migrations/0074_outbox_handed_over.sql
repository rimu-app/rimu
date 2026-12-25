-- Whether the end of a message that is being sent was about to go out in the
-- running attempt. Until then the server cannot have the message; from then
-- on it may. Written before the last bytes go out, so that a crash or the
-- removal of the account can tell the two apart. What an earlier version was
-- sending may have gone out.
ALTER TABLE outbox ADD COLUMN handed_over INTEGER NOT NULL DEFAULT 0;
UPDATE outbox SET handed_over = 1 WHERE state = 'sending';
