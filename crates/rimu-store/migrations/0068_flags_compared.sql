-- Set on a flag change that takes back one the server may or may not have
-- carried out: the message's flags are read first, and only what that one
-- changed is changed back.
ALTER TABLE action ADD COLUMN takes_back INTEGER NOT NULL DEFAULT 0;
