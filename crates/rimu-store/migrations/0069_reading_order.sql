-- The order in which the server answered actions and a sync read mailboxes.
-- A flush and a sync overlap, so what a sync did not find says nothing about
-- an action the server answered after that mailbox was opened. Both sides
-- take a number from one counter, which does not depend on the clock.
CREATE TABLE reading_clock (
    id   INTEGER PRIMARY KEY CHECK (id = 1),
    tick INTEGER NOT NULL
);
INSERT INTO reading_clock (id, tick) VALUES (1, 0);
-- When the last reading of the mailbox that came to its end began; 0 for none.
ALTER TABLE mailbox ADD COLUMN read_at INTEGER NOT NULL DEFAULT 0;
-- When the server had its last word on the action, or, on an opposite that
-- waits for its copy, on the action it reverses.
ALTER TABLE action ADD COLUMN answered_at INTEGER NOT NULL DEFAULT 0;
-- The same for the move that made the copy.
ALTER TABLE copied_move ADD COLUMN answered_at INTEGER NOT NULL DEFAULT 0;
