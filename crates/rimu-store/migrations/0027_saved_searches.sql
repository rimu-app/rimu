-- Saved searches: a search the user named so it can be run again from the
-- sidebar. Kept on this device only; nothing here is sent to a mail server.
CREATE TABLE saved_search (
    id       INTEGER PRIMARY KEY AUTOINCREMENT,
    -- The name shown in the sidebar. Two saved searches may share a name.
    name     TEXT NOT NULL,
    -- The query as typed in the search field, without surrounding spaces.
    query    TEXT NOT NULL,
    -- The order of the results: 'relevance', 'newest_first' or
    -- 'oldest_first' (see saved_searches.rs).
    sort     TEXT NOT NULL,
    -- Sidebar order, ascending; a new saved search goes last.
    position INTEGER NOT NULL,
    -- One saved search per query and order: the same query may be saved
    -- once for each order.
    UNIQUE (query, sort)
);
