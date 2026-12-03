-- The sidebar's numbers, kept up to date by triggers as copies of messages
-- come, go and change flags, so reading them never scans the copies; see
-- "Sidebar counts" in docs/architecture.md. `Store::recount_counts` rebuilds
-- them from the copies (at launch) and must agree with these triggers.
--
-- Flags used below: 1 is "seen" and 2 is "flagged" (`Flags` in types.rs).

-- Per mailbox: its copies and how many of them are unread.
CREATE TABLE mailbox_count (
    mailbox_id INTEGER PRIMARY KEY REFERENCES mailbox(id) ON DELETE CASCADE,
    total      INTEGER NOT NULL DEFAULT 0,
    unread     INTEGER NOT NULL DEFAULT 0
);

-- Which copies a counted set of messages gathers. A copy belongs to `kind`
-- when it carries all of `flags` and its mailbox has `role`; a NULL `role`
-- means any mailbox but Trash and Junk. A kind has either rules with roles
-- or one rule without, so one copy matches at most one rule of a kind.
CREATE TABLE smart_rule (
    kind  TEXT NOT NULL,
    role  TEXT,
    flags INTEGER NOT NULL DEFAULT 0,
    UNIQUE (kind, role)
);

INSERT INTO smart_rule (kind, role, flags) VALUES
    ('inbox', 'inbox', 0),
    ('flagged', NULL, 2),
    ('drafts', 'drafts', 0),
    ('sent', 'sent', 0),
    ('archive', 'archive', 0),
    ('archive', 'all', 0),
    ('junk', 'junk', 0),
    ('trash', 'trash', 0);

-- Per message and kind: how many of the message's copies belong to the kind
-- and how many of those are unread. A message is counted once however many
-- copies it has, and is unread when any of them is. Rows with no copies are
-- deleted.
CREATE TABLE smart_member (
    message_id    INTEGER NOT NULL,
    kind          TEXT NOT NULL,
    copies        INTEGER NOT NULL,
    unread_copies INTEGER NOT NULL,
    PRIMARY KEY (message_id, kind)
) WITHOUT ROWID;

-- Per kind: its messages and how many of them are unread.
CREATE TABLE smart_count (
    kind   TEXT PRIMARY KEY,
    total  INTEGER NOT NULL DEFAULT 0,
    unread INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;

-- Fill the tables from the copies already stored.
INSERT INTO mailbox_count (mailbox_id, total, unread)
SELECT b.id, count(mm.uid), coalesce(sum(mm.flags & 1 = 0), 0)
FROM mailbox b LEFT JOIN mailbox_message mm ON mm.mailbox_id = b.id
GROUP BY b.id;

INSERT INTO smart_member (message_id, kind, copies, unread_copies)
SELECT mm.message_id, r.kind, count(*), sum(mm.flags & 1 = 0)
FROM mailbox_message mm
JOIN mailbox b ON b.id = mm.mailbox_id
JOIN smart_rule r ON (mm.flags & r.flags) = r.flags
    AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END
GROUP BY mm.message_id, r.kind;

INSERT INTO smart_count (kind, total, unread)
SELECT k.kind,
       (SELECT count(*) FROM smart_member m WHERE m.kind = k.kind),
       (SELECT count(*) FROM smart_member m WHERE m.kind = k.kind AND m.unread_copies > 0)
FROM (SELECT DISTINCT kind FROM smart_rule) k;

-- smart_count follows smart_member.
CREATE TRIGGER smart_member_inserted AFTER INSERT ON smart_member
BEGIN
    UPDATE smart_count SET total = total + 1, unread = unread + (NEW.unread_copies > 0) WHERE kind = NEW.kind;
END;

CREATE TRIGGER smart_member_updated AFTER UPDATE OF unread_copies ON smart_member
BEGIN
    UPDATE smart_count SET unread = unread + (NEW.unread_copies > 0) - (OLD.unread_copies > 0) WHERE kind = NEW.kind;
END;

CREATE TRIGGER smart_member_deleted AFTER DELETE ON smart_member
BEGIN
    UPDATE smart_count SET total = total - 1, unread = unread - (OLD.unread_copies > 0) WHERE kind = OLD.kind;
END;

-- A new copy: count it in its mailbox and in every kind it belongs to.
CREATE TRIGGER mailbox_message_counted AFTER INSERT ON mailbox_message
BEGIN
    UPDATE mailbox_count SET total = total + 1, unread = unread + (NEW.flags & 1 = 0)
    WHERE mailbox_id = NEW.mailbox_id;

    INSERT INTO smart_member (message_id, kind, copies, unread_copies)
    SELECT DISTINCT NEW.message_id, r.kind, 0, 0
    FROM smart_rule r JOIN mailbox b ON b.id = NEW.mailbox_id
    WHERE (NEW.flags & r.flags) = r.flags
      AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END
      AND NOT EXISTS (SELECT 1 FROM smart_member m WHERE m.message_id = NEW.message_id AND m.kind = r.kind);

    UPDATE smart_member SET copies = copies + 1, unread_copies = unread_copies + (NEW.flags & 1 = 0)
    WHERE message_id = NEW.message_id AND kind IN (
        SELECT r.kind FROM smart_rule r JOIN mailbox b ON b.id = NEW.mailbox_id
        WHERE (NEW.flags & r.flags) = r.flags
          AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END);
END;

-- A removed copy: take it out of its mailbox's numbers and of its kinds.
CREATE TRIGGER mailbox_message_uncounted AFTER DELETE ON mailbox_message
BEGIN
    UPDATE mailbox_count SET total = total - 1, unread = unread - (OLD.flags & 1 = 0)
    WHERE mailbox_id = OLD.mailbox_id;

    UPDATE smart_member SET copies = copies - 1, unread_copies = unread_copies - (OLD.flags & 1 = 0)
    WHERE message_id = OLD.message_id AND kind IN (
        SELECT r.kind FROM smart_rule r JOIN mailbox b ON b.id = OLD.mailbox_id
        WHERE (OLD.flags & r.flags) = r.flags
          AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END);

    DELETE FROM smart_member WHERE message_id = OLD.message_id AND copies <= 0;
END;

-- A changed copy (flags, or a row reused for another message or mailbox):
-- take the old one out, then count the new one.
CREATE TRIGGER mailbox_message_recounted AFTER UPDATE OF mailbox_id, message_id, flags ON mailbox_message
WHEN OLD.flags <> NEW.flags OR OLD.message_id <> NEW.message_id OR OLD.mailbox_id <> NEW.mailbox_id
BEGIN
    UPDATE mailbox_count SET total = total - 1, unread = unread - (OLD.flags & 1 = 0)
    WHERE mailbox_id = OLD.mailbox_id;

    UPDATE smart_member SET copies = copies - 1, unread_copies = unread_copies - (OLD.flags & 1 = 0)
    WHERE message_id = OLD.message_id AND kind IN (
        SELECT r.kind FROM smart_rule r JOIN mailbox b ON b.id = OLD.mailbox_id
        WHERE (OLD.flags & r.flags) = r.flags
          AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END);

    UPDATE mailbox_count SET total = total + 1, unread = unread + (NEW.flags & 1 = 0)
    WHERE mailbox_id = NEW.mailbox_id;

    INSERT INTO smart_member (message_id, kind, copies, unread_copies)
    SELECT DISTINCT NEW.message_id, r.kind, 0, 0
    FROM smart_rule r JOIN mailbox b ON b.id = NEW.mailbox_id
    WHERE (NEW.flags & r.flags) = r.flags
      AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END
      AND NOT EXISTS (SELECT 1 FROM smart_member m WHERE m.message_id = NEW.message_id AND m.kind = r.kind);

    UPDATE smart_member SET copies = copies + 1, unread_copies = unread_copies + (NEW.flags & 1 = 0)
    WHERE message_id = NEW.message_id AND kind IN (
        SELECT r.kind FROM smart_rule r JOIN mailbox b ON b.id = NEW.mailbox_id
        WHERE (NEW.flags & r.flags) = r.flags
          AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END);

    DELETE FROM smart_member WHERE message_id IN (OLD.message_id, NEW.message_id) AND copies <= 0;
END;

-- A new mailbox starts at zero.
CREATE TRIGGER mailbox_count_created AFTER INSERT ON mailbox
BEGIN
    INSERT INTO mailbox_count (mailbox_id) VALUES (NEW.id);
END;

-- A mailbox about to go: remove its copies while its role can still be
-- read (the foreign key would remove them after the mailbox row is gone).
CREATE TRIGGER mailbox_copies_removed BEFORE DELETE ON mailbox
BEGIN
    DELETE FROM mailbox_message WHERE mailbox_id = OLD.id;
END;

-- A mailbox whose role changed: its copies belong to other kinds now, so
-- the kinds of every message with a copy in it are worked out again.
CREATE TRIGGER mailbox_role_changed AFTER UPDATE OF role ON mailbox
WHEN OLD.role IS NOT NEW.role
BEGIN
    DELETE FROM smart_member
    WHERE message_id IN (SELECT message_id FROM mailbox_message WHERE mailbox_id = NEW.id);

    INSERT INTO smart_member (message_id, kind, copies, unread_copies)
    SELECT mm.message_id, r.kind, count(*), sum(mm.flags & 1 = 0)
    FROM mailbox_message mm
    JOIN mailbox b ON b.id = mm.mailbox_id
    JOIN smart_rule r ON (mm.flags & r.flags) = r.flags
        AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END
    WHERE mm.message_id IN (SELECT message_id FROM mailbox_message WHERE mailbox_id = NEW.id)
    GROUP BY mm.message_id, r.kind;
END;
