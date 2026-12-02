//! The sidebar's numbers, read from counters instead of counted each time.
//!
//! Triggers (migration 0020) keep `mailbox_count`, `smart_member` and
//! `smart_count` in step with `mailbox_message` inside the same transaction
//! as every change. [`Store::recount_counts`] works the numbers out again
//! from the copies and repairs any difference; the app runs it once at
//! launch. See "Sidebar counts" in `docs/architecture.md`.

use rusqlite::{params, Connection, OptionalExtension};

use crate::db::Store;
use crate::error::Result;
use crate::types::{Flags, MailboxId, MailboxRole};

/// Which copies belong to a rule: the copy `mm` in mailbox `b` against the
/// rule `r`. The same condition is written out in the triggers of
/// migration 0020.
const RULE_MATCH: &str = "(mm.flags & r.flags) = r.flags
    AND CASE WHEN r.role IS NULL THEN (b.role IS NULL OR b.role NOT IN ('trash', 'junk')) ELSE b.role IS r.role END";

impl Store {
    /// Work the sidebar's numbers out again from the stored copies and
    /// repair the counters where they differ.
    ///
    /// The counters cannot drift in normal use (triggers change them with
    /// the mail), so this is a safety net against a mistake in the triggers
    /// or a change made around them; it scans every copy once, which takes
    /// about a second for a few hundred thousand messages. Returns how many
    /// counter rows were wrong (zero when all was in order), or a database
    /// error.
    pub fn recount_counts(&self) -> Result<u64> {
        self.write(|tx| {
            let seen = Flags::SEEN.0;
            tx.execute_batch(&format!(
                "CREATE TEMP TABLE IF NOT EXISTS fresh_member (
                     message_id INTEGER NOT NULL, kind TEXT NOT NULL,
                     copies INTEGER NOT NULL, unread_copies INTEGER NOT NULL,
                     PRIMARY KEY (message_id, kind)) WITHOUT ROWID;
                 DELETE FROM fresh_member;
                 INSERT INTO fresh_member (message_id, kind, copies, unread_copies)
                 SELECT mm.message_id, r.kind, count(*), sum(mm.flags & {seen} = 0)
                 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id JOIN smart_rule r ON {RULE_MATCH}
                 GROUP BY mm.message_id, r.kind;"
            ))?;
            // Rows that are wrong or should not exist go; the right ones
            // come back. The triggers on smart_member keep smart_count in
            // step for these rows, and it is then checked on its own.
            let removed = tx.execute(
                "DELETE FROM smart_member WHERE NOT EXISTS (
                     SELECT 1 FROM fresh_member f
                     WHERE f.message_id = smart_member.message_id AND f.kind = smart_member.kind
                       AND f.copies = smart_member.copies AND f.unread_copies = smart_member.unread_copies)",
                [],
            )?;
            let added = tx.execute(
                "INSERT INTO smart_member (message_id, kind, copies, unread_copies)
                 SELECT f.message_id, f.kind, f.copies, f.unread_copies FROM fresh_member f
                 WHERE NOT EXISTS (
                     SELECT 1 FROM smart_member m WHERE m.message_id = f.message_id AND m.kind = f.kind)",
                [],
            )?;
            // A wrong row is both removed and added: count it once.
            let mut fixed = removed.max(added);
            tx.execute("DELETE FROM fresh_member", [])?;
            tx.execute("INSERT INTO smart_count (kind) SELECT DISTINCT kind FROM smart_rule WHERE true ON CONFLICT DO NOTHING", [])?;
            fixed += tx.execute(
                "UPDATE smart_count SET
                     total = (SELECT count(*) FROM smart_member m WHERE m.kind = smart_count.kind),
                     unread = (SELECT count(*) FROM smart_member m WHERE m.kind = smart_count.kind AND m.unread_copies > 0)
                 WHERE total <> (SELECT count(*) FROM smart_member m WHERE m.kind = smart_count.kind)
                    OR unread <> (SELECT count(*) FROM smart_member m WHERE m.kind = smart_count.kind AND m.unread_copies > 0)",
                [],
            )?;
            tx.execute("INSERT INTO mailbox_count (mailbox_id) SELECT id FROM mailbox WHERE true ON CONFLICT DO NOTHING", [])?;
            fixed += tx.execute(
                &format!(
                    "UPDATE mailbox_count SET total = f.total, unread = f.unread
                     FROM (SELECT b.id AS id, count(mm.uid) AS total, coalesce(sum(mm.flags & {seen} = 0), 0) AS unread
                           FROM mailbox b LEFT JOIN mailbox_message mm ON mm.mailbox_id = b.id GROUP BY b.id) f
                     WHERE f.id = mailbox_count.mailbox_id
                       AND (mailbox_count.total <> f.total OR mailbox_count.unread <> f.unread)"
                ),
                [],
            )?;
            Ok(fixed as u64)
        })
    }
}

/// The counter of a mailbox.
///
/// Inputs: a connection and the mailbox. Returns `(total, unread)`, zeros
/// for a mailbox without a counter row.
pub(crate) fn mailbox_counter(conn: &Connection, mailbox: MailboxId) -> Result<(u32, u32)> {
    let row = conn
        .query_row("SELECT total, unread FROM mailbox_count WHERE mailbox_id = ?1", [mailbox.0], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })
        .optional()?;
    Ok(row.unwrap_or((0, 0)))
}

/// The counter of the messages in mailboxes with exactly the given roles.
///
/// Inputs: a connection and the roles. Returns `(total, unread)`, or `None`
/// when no counted kind gathers exactly these roles (the caller then counts
/// the copies).
pub(crate) fn role_counter(conn: &Connection, roles: &[MailboxRole]) -> Result<Option<(u32, u32)>> {
    let wanted = roles.iter().map(|r| format!("'{}'", r.as_str())).collect::<Vec<_>>().join(",");
    let sql = format!(
        "SELECT c.total, c.unread FROM smart_count c
         WHERE (SELECT count(*) FROM smart_rule r WHERE r.kind = c.kind) = ?1
           AND (SELECT count(*) FROM smart_rule r
                WHERE r.kind = c.kind AND r.flags = 0 AND r.role IN ({wanted})) = ?1"
    );
    Ok(conn.query_row(&sql, [roles.len() as i64], |row| Ok((row.get(0)?, row.get(1)?))).optional()?)
}

/// The counter of the messages with a copy carrying all of `flags` outside
/// Trash and Junk.
///
/// Inputs: a connection and the flags. Returns `(total, unread)`, or `None`
/// when no counted kind is defined by exactly these flags (the caller then
/// counts the copies).
pub(crate) fn flag_counter(conn: &Connection, flags: Flags) -> Result<Option<(u32, u32)>> {
    Ok(conn
        .query_row(
            "SELECT c.total, c.unread FROM smart_count c
             WHERE (SELECT count(*) FROM smart_rule r WHERE r.kind = c.kind) = 1
               AND EXISTS (SELECT 1 FROM smart_rule r WHERE r.kind = c.kind AND r.role IS NULL AND r.flags = ?1)",
            params![flags.0],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?)
}
