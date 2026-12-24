-- The newest version of each meeting event a sender has mailed, so an older
-- invitation to it can no longer be answered once it was changed or
-- cancelled. One row per event (or instance of a repeating event), sender
-- and account; it outlives the message it was read from. See "Calendar
-- invites" in docs/architecture.md.
CREATE TABLE invite_version (
    account_id    INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- The event's UID, as written in the invitation.
    uid           TEXT NOT NULL,
    -- The raw RECURRENCE-ID of one instance; '' for the whole event.
    recurrence_id TEXT NOT NULL DEFAULT '',
    -- The verified address the version came from, lower case.
    sender        TEXT NOT NULL,
    -- Its SEQUENCE, then its DTSTAMP (Unix seconds, 0 when unreadable).
    sequence      INTEGER NOT NULL,
    stamped_at    INTEGER NOT NULL,
    -- 1 when it cancels the event.
    cancelled     INTEGER NOT NULL,
    PRIMARY KEY (account_id, uid, recurrence_id, sender)
);
