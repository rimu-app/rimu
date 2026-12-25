-- Which copy an undone move or added label made. The server names it by both
-- numbers of `COPYUID`; `new_uid` had only the second one.
ALTER TABLE action ADD COLUMN new_uidvalidity INTEGER;
-- For a copy it does not name: how far the destination and the action's own
-- mailbox were known when the action was first sent. A copy it made has a
-- higher UID than that.
ALTER TABLE action ADD COLUMN known_uidvalidity INTEGER;
ALTER TABLE action ADD COLUMN known_uid INTEGER;
ALTER TABLE action ADD COLUMN known_home_uid INTEGER;
-- An opposite that waits for its copy takes these four over from the action
-- it reverses, and where that found the message.
ALTER TABLE action ADD COLUMN original_uid INTEGER;
