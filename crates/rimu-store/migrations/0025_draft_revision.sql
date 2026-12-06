-- Counts a draft's saves, so an upload is acknowledged only for the version
-- it carried even when two saves fall in the same second. Drafts saved
-- before this keep their `dirty` mark and start at 0.
ALTER TABLE draft ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;
