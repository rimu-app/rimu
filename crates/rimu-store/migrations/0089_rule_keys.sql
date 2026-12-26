-- A random key (hex) for every rule, which never changes: not when the rule is
-- edited, nor when a recovery puts it into a new database. Backups have it
-- too, so a recovery knows which rule of a backup is which.
ALTER TABLE rule ADD COLUMN key TEXT NOT NULL DEFAULT '';
-- A random value that is another one after every change of the rule's
-- conditions, its actions or the name of a folder they use. The rule has
-- the parts of a backup exactly when both have the same.
ALTER TABLE rule ADD COLUMN revision TEXT NOT NULL DEFAULT '';
UPDATE rule SET key = lower(hex(randomblob(16))), revision = lower(hex(randomblob(16)));
CREATE UNIQUE INDEX rule_by_key ON rule (key) WHERE key != '';

-- Whatever writes a row, it has a key; one that is given stays.
CREATE TRIGGER rule_gets_key AFTER INSERT ON rule WHEN NEW.key = '' BEGIN
    UPDATE rule SET key = lower(hex(randomblob(16))) WHERE id = NEW.id;
END;

CREATE TRIGGER rule_condition_added AFTER INSERT ON rule_condition BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id = NEW.rule_id;
END;
CREATE TRIGGER rule_condition_changed AFTER UPDATE ON rule_condition BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id IN (OLD.rule_id, NEW.rule_id);
END;
CREATE TRIGGER rule_condition_removed AFTER DELETE ON rule_condition BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id = OLD.rule_id;
END;
CREATE TRIGGER rule_action_added AFTER INSERT ON rule_action BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id = NEW.rule_id;
END;
-- Also when its folder is deleted, which sets `mailbox_id` to NULL.
CREATE TRIGGER rule_action_changed AFTER UPDATE ON rule_action BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id IN (OLD.rule_id, NEW.rule_id);
END;
CREATE TRIGGER rule_action_removed AFTER DELETE ON rule_action BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16))) WHERE id = OLD.rule_id;
END;
CREATE TRIGGER rule_folder_renamed AFTER UPDATE OF name ON mailbox WHEN NEW.name != OLD.name BEGIN
    UPDATE rule SET revision = lower(hex(randomblob(16)))
    WHERE id IN (SELECT rule_id FROM rule_action WHERE mailbox_id = NEW.id);
END;
