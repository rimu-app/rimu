-- Undos that were accepted and then had to be given up, kept until the user
-- was told (`lost_undos.rs`). Written in the transaction that gives one up, so
-- neither an error later in the round nor a quit loses it. Often it is not
-- known yet whether anything is lost: the message may be back all the same, or
-- never have left. A row then waits until the mailboxes it names were read.
-- There are hardly ever any rows, so no index is needed.
CREATE TABLE lost_undo (
    id                INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id        INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    -- The undo's own action, which is gone: a later one of the user has a
    -- higher id.
    action_id         INTEGER NOT NULL,
    -- No reference: the message may be deleted before this is told.
    message_id        INTEGER NOT NULL,
    subject           TEXT NOT NULL,
    -- 'move', 'remove_label' or 'add_label', as in `action`: what the undo
    -- was to do.
    kind              TEXT NOT NULL,
    -- Where the message was to be moved from; NULL for a label.
    source_mailbox_id INTEGER REFERENCES mailbox(id) ON DELETE SET NULL,
    -- Where it was to go back to, or the label's mailbox, and the name of that
    -- on the server, in case it is deleted.
    target_mailbox_id INTEGER REFERENCES mailbox(id) ON DELETE SET NULL,
    target_name       TEXT NOT NULL,
    -- The place in `reading_clock` after which these mailboxes have to be read
    -- to their end, 0 when that is not needed.
    read_after        INTEGER NOT NULL,
    -- 1 when nobody knows whether the action was carried out that was to be
    -- undone, or the undo itself: only what is found then counts.
    unsure            INTEGER NOT NULL
);
