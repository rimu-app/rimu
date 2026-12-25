-- Which copy a move or an added label made is known only when the server named
-- it in the answer to that command (`COPYUID`). What was kept to find it by
-- looking goes.
DROP TRIGGER made_copy_went;
ALTER TABLE action DROP COLUMN made;
ALTER TABLE action DROP COLUMN known_uidnext;
ALTER TABLE action DROP COLUMN known_uid;
ALTER TABLE action DROP COLUMN known_uidvalidity;
-- An earlier version kept a copy it had found like one the server named, and
-- nothing tells them apart any more. So it is too late to undo what was done
-- before the upgrade, and an undo that still waits for its copy is given up.
UPDATE action SET new_uid = NULL, new_uidvalidity = NULL WHERE new_uid IS NOT NULL;
