-- Whether an image attached to a draft is sent as a smaller copy, as chosen
-- for that image ("Reduce file size"). The draft keeps the original file;
-- 0: sent as it is, 1: sent reduced.
ALTER TABLE draft_attachment ADD COLUMN reduce_file_size INTEGER NOT NULL DEFAULT 0;
