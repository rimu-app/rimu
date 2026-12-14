-- The user's answers to meeting invitations, so an invitation shows the
-- answer given and an update to it (a higher SEQUENCE) can say so. One row
-- per event (or per instance of a repeating event) and account. See
-- "Calendar invites" in docs/architecture.md.
CREATE TABLE invite_answer (
    account_id    INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- The event's UID, as written in the invitation.
    uid           TEXT NOT NULL,
    -- The raw RECURRENCE-ID of one instance; '' for the whole event.
    recurrence_id TEXT NOT NULL DEFAULT '',
    -- The SEQUENCE of the invitation that was answered.
    sequence      INTEGER NOT NULL,
    -- 0 accepted, 1 tentative, 2 declined.
    answer        INTEGER NOT NULL,
    -- When the answer was given, Unix seconds.
    answered_at   INTEGER NOT NULL,
    PRIMARY KEY (account_id, uid, recurrence_id)
);
