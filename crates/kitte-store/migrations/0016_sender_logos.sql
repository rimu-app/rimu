-- Company logos shown as sender avatars, cached by the domain they were
-- looked up for. A row without bytes is a miss: nothing was found, and the
-- lookup is not retried until the miss is old enough.
CREATE TABLE sender_logo (
    -- Lower-cased lookup domain, e.g. "example.com".
    domain     TEXT PRIMARY KEY,
    -- MIME type of the image; NULL for a miss.
    mime       TEXT,
    -- The image itself; NULL for a miss.
    bytes      BLOB,
    -- Where it came from: 'bimi' or 'favicon'; NULL for a miss.
    source     TEXT,
    -- When the lookup finished, Unix seconds.
    fetched_at INTEGER NOT NULL
) WITHOUT ROWID;
