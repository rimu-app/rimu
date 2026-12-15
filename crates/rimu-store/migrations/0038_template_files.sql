-- Template files: files kept with a template and attached to a message made
-- from it. Only the description is stored here; the bytes are a file of their
-- own named by `key` in the store's template-files directory, so that no other
-- cleanup (the drafts' files, for one) can delete a file a template needs.
-- Removing a template removes its rows; its files are deleted later, when
-- nothing refers to them (see templates.rs).
CREATE TABLE template_file (
    id          INTEGER PRIMARY KEY,
    template_id INTEGER NOT NULL REFERENCES template(id) ON DELETE CASCADE,
    -- Order within the template, ascending.
    position    INTEGER NOT NULL,
    filename    TEXT NOT NULL,
    mime        TEXT NOT NULL,
    -- Size of the file in bytes.
    size        INTEGER NOT NULL,
    -- Random hex id naming the file in the template-files directory.
    key         TEXT NOT NULL
);
