-- The files of a draft, in order, a second time: as a JSON array in the draft's
-- own row, with the fields a backup has of them (`AttachmentData`). When the
-- table of the files is damaged and this row is not, it still says which files
-- the draft has. NULL means that nobody knows: the table was already damaged
-- when this column was added. That stays so, since what is read from such a
-- table later may lack rows as well.
CREATE VIEW draft_file_list AS
    SELECT draft_id, json_group_array(json_object(
               'filename', filename, 'mime', mime, 'inline_cid', inline_cid,
               'reduce_file_size', json(iif(reduce_file_size, 'true', 'false')),
               'file', lower(hex(content_hash))) ORDER BY ord) AS files
    FROM draft_attachment GROUP BY draft_id;
CREATE VIEW left_draft_file_list AS
    SELECT draft_id, json_group_array(json_object(
               'filename', filename, 'mime', mime, 'inline_cid', inline_cid,
               'reduce_file_size', json(iif(reduce_file_size, 'true', 'false')),
               'file', lower(hex(content_hash))) ORDER BY ord) AS files
    FROM left_draft_attachment GROUP BY draft_id;

ALTER TABLE draft ADD COLUMN files TEXT DEFAULT '[]';
UPDATE draft SET files = CASE
    WHEN (SELECT group_concat(integrity_check) FROM pragma_integrity_check('draft_attachment')) = 'ok'
    THEN coalesce((SELECT list.files FROM draft_file_list list WHERE list.draft_id = draft.id), '[]') END;
ALTER TABLE left_draft ADD COLUMN files TEXT DEFAULT '[]';
UPDATE left_draft SET files = CASE
    WHEN (SELECT group_concat(integrity_check) FROM pragma_integrity_check('left_draft_attachment')) = 'ok'
    THEN coalesce((SELECT list.files FROM left_draft_file_list list WHERE list.draft_id = left_draft.id), '[]') END;

-- Whatever writes the rows of the files, the list follows.
CREATE TRIGGER draft_file_added AFTER INSERT ON draft_attachment BEGIN
    UPDATE draft SET files = coalesce((SELECT list.files FROM draft_file_list list WHERE list.draft_id = draft.id), '[]')
    WHERE id = NEW.draft_id AND files IS NOT NULL;
END;
CREATE TRIGGER draft_file_changed AFTER UPDATE ON draft_attachment BEGIN
    UPDATE draft SET files = coalesce((SELECT list.files FROM draft_file_list list WHERE list.draft_id = draft.id), '[]')
    WHERE id IN (OLD.draft_id, NEW.draft_id) AND files IS NOT NULL;
END;
CREATE TRIGGER draft_file_removed AFTER DELETE ON draft_attachment BEGIN
    UPDATE draft SET files = coalesce((SELECT list.files FROM draft_file_list list WHERE list.draft_id = draft.id), '[]')
    WHERE id = OLD.draft_id AND files IS NOT NULL;
END;
CREATE TRIGGER left_draft_file_added AFTER INSERT ON left_draft_attachment BEGIN
    UPDATE left_draft SET files = coalesce((SELECT list.files FROM left_draft_file_list list WHERE list.draft_id = left_draft.id), '[]')
    WHERE id = NEW.draft_id AND files IS NOT NULL;
END;
CREATE TRIGGER left_draft_file_changed AFTER UPDATE ON left_draft_attachment BEGIN
    UPDATE left_draft SET files = coalesce((SELECT list.files FROM left_draft_file_list list WHERE list.draft_id = left_draft.id), '[]')
    WHERE id IN (OLD.draft_id, NEW.draft_id) AND files IS NOT NULL;
END;
CREATE TRIGGER left_draft_file_removed AFTER DELETE ON left_draft_attachment BEGIN
    UPDATE left_draft SET files = coalesce((SELECT list.files FROM left_draft_file_list list WHERE list.draft_id = left_draft.id), '[]')
    WHERE id = OLD.draft_id AND files IS NOT NULL;
END;
