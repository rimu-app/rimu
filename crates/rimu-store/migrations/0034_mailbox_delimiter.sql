-- The hierarchy delimiter the server gives each mailbox in its LIST answer
-- ("/" or "."), so a folder can be created inside another and renamed with
-- its subfolders. NULL until the next sync lists the mailbox, and for a
-- server that lists no delimiter (a flat namespace). See "Folder
-- management" in docs/architecture.md.
ALTER TABLE mailbox ADD COLUMN delimiter TEXT;
