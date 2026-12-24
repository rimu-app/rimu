-- When the server first refused a queued change for a reason that may pass
-- (it is busy, say), Unix seconds; NULL when it has not. The change is sent
-- again after a growing pause and given up a day later.
ALTER TABLE action ADD COLUMN refused_since INTEGER;
