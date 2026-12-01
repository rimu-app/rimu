-- The downloaded copy of the known-tracker list (see "Tracker list" in
-- docs/architecture.md). At most one row (id = 1). A row without a body
-- records only when the list was last checked.
CREATE TABLE tracker_list (
    id            INTEGER PRIMARY KEY CHECK (id = 1),
    -- The URL the list was checked at; validators only apply to it.
    url           TEXT NOT NULL,
    -- The list text as downloaded and validated; NULL when none was kept.
    body          TEXT,
    -- The list's revision, from its header; NULL without a body.
    revision      INTEGER,
    -- When the body was downloaded, Unix seconds; NULL without a body.
    fetched_at    INTEGER,
    -- When the list was last checked, whatever the outcome, Unix seconds.
    checked_at    INTEGER NOT NULL,
    -- HTTP validators for a conditional request; NULL when not sent.
    etag          TEXT,
    last_modified TEXT,
    -- The last check failed: when, Unix seconds, and why. Cleared by the
    -- next check that succeeds.
    failed_at     INTEGER,
    failure       TEXT
);
