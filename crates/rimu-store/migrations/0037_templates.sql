-- Templates: a text the person writes often, kept under a name so it can be
-- put into a new message. Global: shared by every account, kept on this
-- device only. Attachments of a template are not stored here yet; a later
-- migration can add a template_attachment table that points at template(id).
CREATE TABLE template (
    id       INTEGER PRIMARY KEY,
    -- The name shown in the list, without surrounding spaces.
    name     TEXT NOT NULL,
    -- The name without surrounding spaces and in lower case (Unicode), so
    -- that two names differing only in case or edge spaces collide.
    name_key TEXT NOT NULL UNIQUE,
    -- The subject the template puts into a message; may be empty.
    subject  TEXT NOT NULL DEFAULT '',
    -- The text, as Markdown.
    markdown TEXT NOT NULL
);
