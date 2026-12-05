-- Mail rules: per account, "when new mail in the Inbox matches these
-- conditions, do these actions". Rules of an account run in ascending
-- position.
CREATE TABLE rule (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    name       TEXT NOT NULL,
    enabled    INTEGER NOT NULL DEFAULT 1,
    -- 'all': every condition must match; 'any': one is enough.
    match_mode TEXT NOT NULL,
    position   INTEGER NOT NULL
);
CREATE INDEX rule_by_account ON rule (account_id, position);

-- A rule's conditions, in the order the user wrote them. `field` and `test`
-- are names (see rules.rs); a name this build does not know fails the load
-- instead of dropping the condition.
CREATE TABLE rule_condition (
    rule_id INTEGER NOT NULL REFERENCES rule(id) ON DELETE CASCADE,
    ord     INTEGER NOT NULL,
    field   TEXT NOT NULL,
    test    TEXT NOT NULL,
    -- What to look for; empty for the yes/no tests.
    text    TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (rule_id, ord)
) WITHOUT ROWID;

-- A rule's actions, in order. `kind` is a name like the ones above.
CREATE TABLE rule_action (
    rule_id    INTEGER NOT NULL REFERENCES rule(id) ON DELETE CASCADE,
    ord        INTEGER NOT NULL,
    kind       TEXT NOT NULL,
    -- The label or folder of 'add_label' and 'move_to'. NULL once that
    -- mailbox is gone: the rule is then skipped and reported, not run.
    mailbox_id INTEGER REFERENCES mailbox(id) ON DELETE SET NULL,
    PRIMARY KEY (rule_id, ord)
) WITHOUT ROWID;
CREATE INDEX rule_action_by_mailbox ON rule_action (mailbox_id);

-- Where a message stands with the rules: 0 they will not run on their own
-- (mail from before, mail from a mailbox's first sync, mail already
-- processed); 1 stored by a later sync outside the Inbox, so it may still
-- reach the Inbox; 2 in the Inbox and waiting for the rules step.
ALTER TABLE message ADD COLUMN rules_state INTEGER NOT NULL DEFAULT 0;
CREATE INDEX message_rules_state ON message (account_id, rules_state) WHERE rules_state != 0;

-- Set by the "don't notify" rule action: the message is left out of new-mail
-- notifications. Local only.
ALTER TABLE message ADD COLUMN quiet INTEGER NOT NULL DEFAULT 0;
