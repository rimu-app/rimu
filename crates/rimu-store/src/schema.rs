//! Schema migrations, tracked by SQLite's `PRAGMA user_version`.

use rusqlite::Connection;

use crate::error::{Result, StoreError};

/// Migration scripts in order; script `i` upgrades version `i` to `i + 1`.
const MIGRATIONS: &[&str] = &[
    include_str!("../migrations/0001_init.sql"),
    include_str!("../migrations/0002_actions.sql"),
    include_str!("../migrations/0003_outbox.sql"),
    include_str!("../migrations/0004_signature.sql"),
    include_str!("../migrations/0005_addresses.sql"),
    include_str!("../migrations/0006_gmail_ids.sql"),
    include_str!("../migrations/0007_drafts.sql"),
    include_str!("../migrations/0008_done_actions.sql"),
    include_str!("../migrations/0009_server_drafts.sql"),
    include_str!("../migrations/0010_account_auth.sql"),
    include_str!("../migrations/0011_remote_senders.sql"),
    include_str!("../migrations/0012_account_username.sql"),
    include_str!("../migrations/0013_sender_addresses.sql"),
    include_str!("../migrations/0014_outbox_times.sql"),
    include_str!("../migrations/0015_draft_forward_of.sql"),
    include_str!("../migrations/0016_sender_logos.sql"),
    include_str!("../migrations/0017_tracker_list.sql"),
    include_str!("../migrations/0018_outbox_thread.sql"),
    include_str!("../migrations/0019_system_search.sql"),
    include_str!("../migrations/0020_sidebar_counts.sql"),
    include_str!("../migrations/0021_clean_previews.sql"),
    include_str!("../migrations/0022_draft_quoted.sql"),
    include_str!("../migrations/0023_signature_options.sql"),
    include_str!("../migrations/0024_rules.sql"),
    include_str!("../migrations/0025_draft_revision.sql"),
    include_str!("../migrations/0026_action_generation.sql"),
    include_str!("../migrations/0027_saved_searches.sql"),
    include_str!("../migrations/0028_account_label.sql"),
    include_str!("../migrations/0029_blocked_senders.sql"),
    include_str!("../migrations/0030_unsubscribe_requests.sql"),
    include_str!("../migrations/0031_snooze.sql"),
    include_str!("../migrations/0032_outbox_scheduled.sql"),
    include_str!("../migrations/0033_invite_answer.sql"),
    include_str!("../migrations/0034_mailbox_delimiter.sql"),
    include_str!("../migrations/0035_mailbox_id_floor.sql"),
    include_str!("../migrations/0036_account_id_floor.sql"),
    include_str!("../migrations/0037_templates.sql"),
    include_str!("../migrations/0038_template_files.sql"),
    include_str!("../migrations/0039_draft_adds_signature.sql"),
    include_str!("../migrations/0040_signing_keys.sql"),
    include_str!("../migrations/0041_pgp_key_addresses.sql"),
    include_str!("../migrations/0042_encrypted_mail.sql"),
    include_str!("../migrations/0043_draft_attachment_reduce_file_size.sql"),
    include_str!("../migrations/0044_sign_outgoing.sql"),
    include_str!("../migrations/0045_cancelled_sign.sql"),
    include_str!("../migrations/0046_cancelled_footer.sql"),
    include_str!("../migrations/0047_outbox_footer.sql"),
    include_str!("../migrations/0048_cancelled_anchor.sql"),
    include_str!("../migrations/0049_relist_encrypted_in_system_search.sql"),
    include_str!("../migrations/0050_message_header_id_index.sql"),
    include_str!("../migrations/0051_garbled_text.sql"),
    include_str!("../migrations/0052_draft_copies.sql"),
    include_str!("../migrations/0053_plain_names.sql"),
    include_str!("../migrations/0054_action_refused.sql"),
    include_str!("../migrations/0055_invite_version.sql"),
    include_str!("../migrations/0056_winmail_files.sql"),
    include_str!("../migrations/0057_sent_marks.sql"),
    include_str!("../migrations/0058_search_marks.sql"),
    include_str!("../migrations/0059_imap_security.sql"),
    include_str!("../migrations/0060_action_batches.sql"),
    include_str!("../migrations/0062_restored_data.sql"),
    include_str!("../migrations/0063_scans.sql"),
    include_str!("../migrations/0064_files_in_the_text.sql"),
    include_str!("../migrations/0065_draft_copies_unrecorded.sql"),
    include_str!("../migrations/0066_copied_moves.sql"),
    include_str!("../migrations/0067_copies_of_moves.sql"),
    include_str!("../migrations/0068_flags_compared.sql"),
    include_str!("../migrations/0069_reading_order.sql"),
    include_str!("../migrations/0070_undone_copies.sql"),
    include_str!("../migrations/0071_stale_index.sql"),
    include_str!("../migrations/0072_encryption_known.sql"),
    include_str!("../migrations/0073_outbox_delivery_doubt.sql"),
    include_str!("../migrations/0074_outbox_handed_over.sql"),
    include_str!("../migrations/0075_opposites.sql"),
    include_str!("../migrations/0076_made_copies.sql"),
    include_str!("../migrations/0077_acted_on_copies.sql"),
    include_str!("../migrations/0078_template_keys.sql"),
    include_str!("../migrations/0079_outside_only.sql"),
    include_str!("../migrations/0080_named_copies_only.sql"),
    include_str!("../migrations/0081_left_drafts.sql"),
    include_str!("../migrations/0082_files_as_attached.sql"),
    include_str!("../migrations/0083_found_copies.sql"),
    include_str!("../migrations/0086_tags_in_previews.sql"),
    include_str!("../migrations/0087_draft_keys.sql"),
    include_str!("../migrations/0088_stored_stand_ins.sql"),
    include_str!("../migrations/0089_rule_keys.sql"),
    include_str!("../migrations/0090_snooze_keys.sql"),
    include_str!("../migrations/0091_draft_files.sql"),
    include_str!("../migrations/0092_lost_undos.sql"),
    include_str!("../migrations/0093_synthetic_ids.sql"),
    include_str!("../migrations/0094_arrived_mail.sql"),
    include_str!("../migrations/0095_settled_undos.sql"),
    include_str!("../migrations/0096_retired_sources.sql"),
    include_str!("../migrations/0097_contact_counts.sql"),
    include_str!("../migrations/0098_invite_senders.sql"),
    include_str!("../migrations/0099_encrypt_outgoing.sql"),
    include_str!("../migrations/0100_draft_may_hold_original.sql"),
];

/// The newest schema version this build knows.
///
/// Returns the version a migrated database has.
pub(crate) fn supported_version() -> u32 {
    MIGRATIONS.len() as u32
}

/// The schema version of a database.
///
/// Input: an open connection. Returns the version; 0 for an empty database.
pub(crate) fn version_of(conn: &Connection) -> Result<u32> {
    Ok(conn.query_row("PRAGMA user_version", [], |row| row.get(0))?)
}

/// Bring the database up to the newest schema version.
///
/// Input: an open connection. Each pending script runs in its own
/// transaction together with the version bump, so a failed migration leaves
/// the database at the previous version. Returns the resulting version, or
/// [`StoreError::SchemaTooNew`] if the file comes from a newer build.
pub(crate) fn migrate(conn: &mut Connection) -> Result<u32> {
    let supported = supported_version();
    let mut version = version_of(conn)?;
    if version > supported {
        return Err(StoreError::SchemaTooNew { found: version, supported });
    }
    while version < supported {
        let tx = conn.transaction()?;
        tx.execute_batch(MIGRATIONS[version as usize])?;
        version += 1;
        tx.pragma_update(None, "user_version", version)?;
        tx.commit()?;
    }
    Ok(version)
}

/// Bring an empty database to an older schema, for tests.
///
/// Inputs: the connection and the version.
#[cfg(test)]
pub(crate) fn migrate_to(conn: &Connection, version: u32) {
    for script in &MIGRATIONS[..version as usize] {
        conn.execute_batch(script).unwrap();
    }
    conn.pragma_update(None, "user_version", version).unwrap();
}

/// The version a database had before a change of the schema, for tests.
///
/// Input: a text only the script of that change has. Returns the version.
#[cfg(test)]
pub(crate) fn version_before(change: &str) -> u32 {
    MIGRATIONS.iter().position(|script| script.contains(change)).unwrap() as u32
}

#[cfg(test)]
mod tests {
    use rusqlite::OptionalExtension;

    use super::*;

    #[test]
    fn migrates_fresh_database_and_is_idempotent() {
        let mut conn = Connection::open_in_memory().unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let tables: u32 = conn
            .query_row("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'message'", [], |r| r.get(0))
            .unwrap();
        assert_eq!(tables, 1);
    }

    /// Names stored with characters that reverse the text after them lose
    /// those, and other names stay.
    #[test]
    fn stored_names_lose_the_characters_that_reverse_them() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..52] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 52).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        let rows = [
            ("Bank\u{202E}knaB\u{202C}", Some("BankknaB")),
            ("\u{2066}\u{2069}", None),
            ("علی\u{200C}رضا ⁅x⁆", Some("علی\u{200C}رضا ⁅x⁆")),
        ];
        for (id, (name, _)) in (1i64..).zip(rows) {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, from_name, size)
                 VALUES (?1, 1, ?2, ?3, 1, ?4, 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x"), name],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO attachment (message_id, ord, filename, mime, size) VALUES (?1, 0, ?2, 'text/plain', 1)",
                rusqlite::params![id, name],
            )
            .unwrap();
        }
        migrate(&mut conn).unwrap();
        for (id, (_, expected)) in (1i64..).zip(rows) {
            for sql in
                ["SELECT from_name FROM message WHERE id = ?1", "SELECT filename FROM attachment WHERE message_id = ?1"]
            {
                let stored: Option<String> = conn.query_row(sql, [id], |row| row.get(0)).unwrap();
                assert_eq!(stored.as_deref(), expected);
            }
        }
    }

    /// Drafts and deletions from before the copies were kept say so; those
    /// with a known copy do not.
    #[test]
    fn stored_drafts_without_known_copies_are_marked() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN copies_unrecorded")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute_batch(
            "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
             INSERT INTO draft (id, account_id, to_list, subject, markdown, updated_at, message_id)
             VALUES (1, 1, '', '', '', 0, 'old@x'), (2, 1, '', '', '', 0, 'known@x');
             INSERT INTO draft_tombstone (account_id, message_id) VALUES (1, 'old-gone@x'), (1, 'known-gone@x');
             INSERT INTO draft_copy (account_id, message_id, content_hash) VALUES (1, 'known@x', x'01'), (1, 'known-gone@x', x'02');",
        )
        .unwrap();
        migrate(&mut conn).unwrap();
        let marked: Vec<String> = conn
            .prepare(
                "SELECT message_id FROM draft WHERE copies_unrecorded = 1
                 UNION ALL SELECT message_id FROM draft_tombstone WHERE copies_unrecorded = 1",
            )
            .unwrap()
            .query_map([], |row| row.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(marked, ["old@x", "old-gone@x"]);
    }

    /// Drafts and unsent messages from before there were permanent keys get
    /// one each, and so does every new one that is written without.
    #[test]
    fn stored_drafts_and_messages_get_a_key_each() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("draft_gets_key")).unwrap();
        migrate_to(&conn, version as u32);
        let insert = |conn: &Connection, id: i64| {
            conn.execute_batch(&format!(
                "INSERT INTO draft (id, account_id, updated_at) VALUES ({id}, 1, 0);
                 INSERT INTO left_draft (id, updated_at) VALUES ({id}, 0);
                 INSERT INTO outbox (id, account_id, content_hash, mail_from, rcpt_to, not_before) VALUES ({id}, 1, x'01', '', '', 0);"
            ))
            .unwrap();
        };
        conn.execute_batch("INSERT INTO account (id, email) VALUES (1, 'me@example.com')").unwrap();
        insert(&conn, 1);
        insert(&conn, 2);
        migrate(&mut conn).unwrap();
        insert(&conn, 3);
        assert_eq!(conn.last_insert_rowid(), 3);
        let sql = "SELECT count(DISTINCT key) FROM (SELECT key FROM draft UNION ALL SELECT key FROM left_draft
                                                    UNION ALL SELECT key FROM outbox) WHERE length(key) = 32";
        assert_eq!(conn.query_row(sql, [], |row| row.get::<_, i64>(0)).unwrap(), 9);
    }

    /// Drafts from before there was a list of their files in their own row get
    /// it, in order, and it follows every change of the files.
    #[test]
    fn stored_drafts_list_their_files() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "foreign_keys", true).unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("draft_file_list")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute_batch("INSERT INTO account (id, email) VALUES (1, 'me@example.com')").unwrap();
        for table in ["draft", "left_draft"] {
            let account = if table == "draft" { ("account_id, ", "1, ") } else { ("", "") };
            conn.execute_batch(&format!(
                "INSERT INTO {table} (id, {0}updated_at) VALUES (1, {1}0), (2, {1}0);
                 INSERT INTO {table}_attachment
                     (draft_id, ord, filename, mime, inline_cid, content_hash, reduce_file_size)
                 VALUES (1, 10, 'last \"x\".txt', 'text/plain', NULL, x'0A', 0),
                        (1, 2, 'first.png', 'image/png', 'a@x', x'FF', 1);",
                account.0, account.1
            ))
            .unwrap();
        }
        migrate(&mut conn).unwrap();
        let listed = |conn: &Connection, table: &str| -> Vec<Vec<serde_json::Value>> {
            let mut stmt = conn.prepare(&format!("SELECT files FROM {table} ORDER BY id")).unwrap();
            let rows = stmt.query_map([], |row| row.get::<_, String>(0)).unwrap();
            rows.map(|list| serde_json::from_str(&list.unwrap()).unwrap()).collect()
        };
        let file = |filename: &str, mime: &str, cid: Option<&str>, file: &str, reduce: bool| {
            serde_json::json!({
                "filename": filename, "mime": mime, "inline_cid": cid, "reduce_file_size": reduce, "file": file
            })
        };
        let first = file("first.png", "image/png", Some("a@x"), "ff", true);
        let last = file("last \"x\".txt", "text/plain", None, "0a", false);
        let renamed = file("new.png", "image/png", Some("a@x"), "ff", true);
        for table in ["draft", "left_draft"] {
            assert_eq!(listed(&conn, table), [vec![first.clone(), last.clone()], vec![]], "{table}");
            for (change, expected) in [
                ("UPDATE {} SET filename = 'new.png' WHERE ord = 2", [vec![renamed.clone(), last.clone()], vec![]]),
                ("UPDATE {} SET draft_id = 2 WHERE ord = 2", [vec![last.clone()], vec![renamed.clone()]]),
                ("DELETE FROM {} WHERE draft_id = 1", [vec![], vec![renamed.clone()]]),
            ] {
                conn.execute_batch(&change.replace("{}", &format!("{table}_attachment"))).unwrap();
                assert_eq!(listed(&conn, table), expected, "{table}: {change}");
            }
            conn.execute_batch(&format!("DELETE FROM {table} WHERE id = 2")).unwrap();
            assert_eq!(listed(&conn, table), [Vec::<serde_json::Value>::new()], "{table}");
            // An unknown list stays unknown, whatever is written.
            conn.execute_batch(&format!(
                "UPDATE {table} SET files = NULL;
                 INSERT INTO {table}_attachment (draft_id, ord, filename, mime, content_hash)
                 VALUES (1, 0, 'a', 'b', x'01');"
            ))
            .unwrap();
            let unknown = format!("SELECT files IS NULL FROM {table}");
            assert!(conn.query_row(&unknown, [], |row| row.get::<_, bool>(0)).unwrap(), "{table}");
        }
    }

    /// Templates from before the list get it too, in order, and it follows
    /// every change of the files.
    #[test]
    fn stored_templates_list_their_files() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "foreign_keys", true).unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("template_file_list")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute_batch(
            "INSERT INTO template (id, name, name_key, markdown) VALUES (1, 'A', 'a', ''), (2, 'B', 'b', '');
             INSERT INTO template_file (id, template_id, position, filename, mime, size, key) VALUES
                 (1, 1, 1, 'last', 'm', 1, 'k1'), (2, 1, 0, 'first', 'm', 1, 'k2'), (3, 1, 1, 'last', 'm', 1, 'k1');",
        )
        .unwrap();
        migrate(&mut conn).unwrap();
        let listed = |conn: &Connection| -> Vec<Vec<serde_json::Value>> {
            let mut stmt = conn.prepare("SELECT files FROM template ORDER BY id").unwrap();
            let rows = stmt.query_map([], |row| row.get::<_, String>(0)).unwrap();
            rows.map(|list| serde_json::from_str(&list.unwrap()).unwrap()).collect()
        };
        let file = |id: i64, filename: &str, key: &str| serde_json::json!({ "id": id, "filename": filename, "mime": "m", "key": key });
        let (first, last, again) = (file(2, "first", "k2"), file(1, "last", "k1"), file(3, "last", "k1"));
        assert_eq!(listed(&conn), [vec![first.clone(), last.clone(), again.clone()], vec![]]);
        let new = file(4, "new", "k4");
        for (change, expected) in [
            (
                "UPDATE template_file SET template_id = 2 WHERE id = 2",
                [vec![last.clone(), again.clone()], vec![first.clone()]],
            ),
            (
                "INSERT INTO template_file (id, template_id, position, filename, mime, size, key)
                 VALUES (4, 2, 1, 'new', 'm', 1, 'k4')",
                [vec![last.clone(), again.clone()], vec![first.clone(), new.clone()]],
            ),
            ("DELETE FROM template_file WHERE id IN (1, 2)", [vec![again.clone()], vec![new.clone()]]),
        ] {
            conn.execute_batch(change).unwrap();
            assert_eq!(listed(&conn), expected, "{change}");
        }
        conn.execute_batch(
            "UPDATE template SET files = NULL WHERE id = 1; DELETE FROM template_file WHERE template_id = 1;
             DELETE FROM template WHERE id = 2;",
        )
        .unwrap();
        let unknown = conn.query_row("SELECT files IS NULL FROM template", [], |row| row.get::<_, bool>(0));
        assert!(unknown.unwrap(), "an unknown list stays unknown, whatever is written");
    }

    /// Where a table of files is damaged already, nothing gets a list that
    /// looks certain. A page that cannot be read stops the migration, and the
    /// store counts as damaged, or leaves the lists unknown; so does one that
    /// can, with its rows out of order so that some are not found.
    #[test]
    fn rows_with_a_damaged_table_of_files_list_none_for_certain() {
        use std::os::unix::fs::FileExt;
        let tables =
            [("draft", "draft_attachment"), ("left_draft", "left_draft_attachment"), ("template", "template_file")];
        for (damaged, files) in tables {
            for is_readable in [false, true] {
                let case = format!("{files}, readable: {is_readable}");
                let dir = tempfile::tempdir().unwrap();
                let path = dir.path().join("test.db");
                let conn = Connection::open(&path).unwrap();
                let version = MIGRATIONS.iter().position(|script| script.contains("draft_file_list")).unwrap() as u32;
                migrate_to(&conn, version);
                conn.pragma_update(None, "user_version", version).unwrap();
                conn.execute_batch(
                    "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                     INSERT INTO draft (id, account_id, updated_at) VALUES (1, 1, 0), (2, 1, 0);
                     INSERT INTO left_draft (id, updated_at) VALUES (1, 0), (2, 0);
                     INSERT INTO template (id, name, name_key, markdown) VALUES (1, 'A', 'a', ''), (2, 'B', 'b', '');
                     INSERT INTO draft_attachment (draft_id, ord, filename, mime, content_hash)
                     VALUES (1, 0, 'a', 'b', x'01'), (2, 0, 'c', 'd', x'02');
                     INSERT INTO left_draft_attachment (draft_id, ord, filename, mime, content_hash)
                     VALUES (1, 0, 'a', 'b', x'01'), (2, 0, 'c', 'd', x'02');
                     INSERT INTO template_file (template_id, position, filename, mime, size, key)
                     VALUES (1, 0, 'a', 'b', 1, 'k1'), (2, 0, 'c', 'd', 1, 'k2');",
                )
                .unwrap();
                let page = "SELECT (rootpage - 1) * page_size, page_size FROM sqlite_master, pragma_page_size
                            WHERE name = ?1";
                let (start, size): (i64, i64) =
                    conn.query_row(page, [files], |row| Ok((row.get(0)?, row.get(1)?))).unwrap();
                conn.close().unwrap();
                let file = std::fs::OpenOptions::new().read(true).write(true).open(&path).unwrap();
                if is_readable {
                    // The places of the two rows on the page, after its header.
                    let mut places = [0; 4];
                    file.read_exact_at(&mut places, start as u64 + 8).unwrap();
                    places.rotate_left(2);
                    file.write_all_at(&places, start as u64 + 8).unwrap();
                } else {
                    file.write_all_at(&vec![0xAA; size as usize], start as u64).unwrap();
                }
                drop(file);
                let mut conn = Connection::open(&path).unwrap();
                match migrate(&mut conn) {
                    Ok(_) => {
                        for (table, _) in tables {
                            let sql = format!("SELECT count(*) FROM {table} WHERE files IS NULL");
                            let unknown: i64 = conn.query_row(&sql, [], |row| row.get(0)).unwrap();
                            assert_eq!(unknown, if table == damaged { 2 } else { 0 }, "{case}: {table}");
                        }
                    }
                    Err(error) => {
                        assert!(!is_readable, "{case}: {error:?}");
                        assert_eq!(error.problem(), Some(crate::StoreProblem::Damaged), "{case}");
                        assert_eq!(version_of(&conn).unwrap(), version, "{case}");
                    }
                }
            }
        }
    }

    /// Rules from before there were permanent keys get one each. A key never
    /// changes, and the revision does with every change of a part.
    #[test]
    fn rules_have_a_key_and_a_revision_of_their_parts() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "foreign_keys", true).unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("rule_gets_key")).unwrap();
        migrate_to(&conn, version as u32);
        let insert = |conn: &Connection, id: i64| {
            conn.execute_batch(&format!(
                "INSERT INTO mailbox (id, account_id, name) VALUES ({id}, 1, 'Folder {id}');
                 INSERT INTO rule (id, account_id, name, match_mode, position) VALUES ({id}, 1, 'Rule', 'all', {id});
                 INSERT INTO rule_condition (rule_id, ord, field, test, text) VALUES ({id}, 0, 'subject', 'contains', 'x');
                 INSERT INTO rule_action (rule_id, ord, kind, mailbox_id) VALUES ({id}, 0, 'move_to', {id});"
            ))
            .unwrap();
        };
        conn.execute_batch("INSERT INTO account (id, email) VALUES (1, 'me@example.com')").unwrap();
        insert(&conn, 1);
        insert(&conn, 2);
        migrate(&mut conn).unwrap();
        insert(&conn, 3);
        let keys = "SELECT count(DISTINCT key) + count(DISTINCT revision) FROM rule
                    WHERE length(key) = 32 AND length(revision) = 32";
        assert_eq!(conn.query_row(keys, [], |row| row.get::<_, i64>(0)).unwrap(), 6);
        let stamps = |conn: &Connection| -> Vec<(String, String)> {
            let mut stmt = conn.prepare("SELECT key, revision FROM rule ORDER BY id").unwrap();
            let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?))).unwrap();
            rows.collect::<rusqlite::Result<_>>().unwrap()
        };
        for (change, is_new) in [
            ("UPDATE rule SET name = 'New', enabled = 0, position = 9 WHERE id = 1", false),
            ("UPDATE mailbox SET uidnext = 7, name = name WHERE id = 1", false),
            ("UPDATE rule_condition SET text = 'y' WHERE rule_id = 1", true),
            ("INSERT INTO rule_condition (rule_id, ord, field, test) VALUES (1, 1, 'subject', 'is')", true),
            ("DELETE FROM rule_condition WHERE rule_id = 1 AND ord = 1", true),
            ("UPDATE rule_action SET kind = 'add_label' WHERE rule_id = 1", true),
            ("INSERT INTO rule_action (rule_id, ord, kind) VALUES (1, 1, 'star')", true),
            ("DELETE FROM rule_action WHERE rule_id = 1 AND ord = 1", true),
            ("UPDATE mailbox SET name = 'Renamed' WHERE id = 1", true),
            ("DELETE FROM mailbox WHERE id = 1", true),
        ] {
            let before = stamps(&conn);
            conn.execute_batch(change).unwrap();
            let after = stamps(&conn);
            assert_eq!(after[0].0, before[0].0, "{change}");
            assert_eq!(after[0].1 != before[0].1, is_new, "{change}");
            assert_eq!(after[1..], before[1..], "{change}");
        }
    }

    /// The migration that adds the table `garbled_text` lists the messages
    /// whose stored text looks garbled, in each form it takes, and leaves
    /// ordinary mail in many alphabets alone.
    #[test]
    fn stored_garbled_messages_are_listed() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("CREATE TABLE garbled_text")).unwrap();
        for script in &MIGRATIONS[..version] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", version as u32).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        /// Subject, sender's name, preview, file name, and whether it is listed.
        type Row = (&'static str, Option<&'static str>, &'static str, Option<&'static str>, bool);
        let rows: [Row; 11] = [
            ("\u{FFFD}\u{FFFD}\u{36C}", None, "", None, true),
            ("Hello", Some("\u{FFFD}\u{FFFD}С\u{FFFD}"), "Hello", None, true),
            ("Hello", None, "\u{1b}$B$*@$\u{1b}(B", None, true),
            ("Hello", None, "Hello", Some("\u{FFFD}\u{FFFD}.txt"), true),
            // Two Chinese characters whose bytes happen to be valid UTF-8.
            ("Hello", Some("\u{36C}\u{3A2}"), "Hello", None, true),
            ("Hello", Some("\u{5A2}"), "Hello", None, true),
            ("Счёт за ноябрь — «Ёлка»", Some("Анна"), "Добрый день, № 5", Some("счёт.pdf"), false),
            ("Déjà payé à l’hôtel", Some("Renée Müller"), "Voilà 5 €, ½ · ÿ", None, false),
            ("报价单和合同", Some("山田太郎"), "안녕하세요 👋", Some("见.txt"), false),
            ("Re: a-b [x] ^ ]", Some("O'Neil"), "", None, false),
            ("", None, "", None, false),
        ];
        for (id, (subject, name, preview, file, _)) in (1i64..).zip(rows) {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, subject, from_name, preview,
                                      size)
                 VALUES (?1, 1, ?2, ?3, 1, ?4, ?5, ?6, 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x"), subject, name, preview],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO attachment (message_id, ord, filename, mime, size) VALUES (?1, 0, ?2, 'text/plain', 1)",
                rusqlite::params![id, file],
            )
            .unwrap();
        }
        migrate(&mut conn).unwrap();
        for (id, row) in (1i64..).zip(rows) {
            let listed: bool = conn
                .query_row("SELECT EXISTS (SELECT 1 FROM garbled_text WHERE message_id = ?1)", [id], |r| r.get(0))
                .unwrap();
            assert_eq!(listed, row.4, "{row:?}");
        }
    }

    /// Migration 56 lists the messages with a `winmail.dat` to be read
    /// again, next to those already waiting, and no others.
    #[test]
    fn stored_messages_with_a_winmail_file_are_listed() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..55] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 55).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        let files = [
            (1, Some("winmail.dat"), "application/ms-tnef"),
            (2, Some("WINMAIL.DAT"), "application/octet-stream"),
            (3, None, "application/vnd.ms-tnef"),
            (4, Some("data.dat"), "application/octet-stream"),
            (5, None, "application/pdf"),
        ];
        for (id, file, mime) in files {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, subject, preview, size)
                 VALUES (?1, 1, ?2, ?3, 1, '', '', 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x")],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO attachment (message_id, ord, filename, mime, size) VALUES (?1, 0, ?2, ?3, 1)",
                rusqlite::params![id, file, mime],
            )
            .unwrap();
        }
        conn.execute("INSERT INTO garbled_text (message_id) VALUES (1), (4)", []).unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let listed: Vec<i64> = conn
            .prepare("SELECT message_id FROM garbled_text ORDER BY message_id")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(listed, vec![1, 2, 3, 4]);
    }

    /// Migration 86 lists the messages whose preview may hold an HTML tag to
    /// be read again, next to those already waiting, and no others.
    #[test]
    fn stored_messages_with_tags_in_the_preview_are_listed() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("Previews with HTML tags")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        let previews = [
            (1, "<link rel=stylesheet href=https://cdn.example.com/a.css> The Weekly"),
            (2, "Dear Anna,<BR>hello"),
            (3, "Hello</p>"),
            (4, "Done <!-- id: 5 -->"),
            (5, "I <3 you, 1 < 2"),
            (6, "Hello"),
            (7, "Cut off at <a hr"),
        ];
        for (id, preview) in previews {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, subject, preview, size)
                 VALUES (?1, 1, ?2, ?3, 1, '', ?4, 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x"), preview],
            )
            .unwrap();
        }
        conn.execute("INSERT INTO garbled_text (message_id) VALUES (1), (6)", []).unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let listed: Vec<i64> = conn
            .prepare("SELECT message_id FROM garbled_text ORDER BY message_id")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(listed, vec![1, 2, 3, 4, 6, 7]);
    }

    /// The migration that adds the table `scan` puts stored attachments that
    /// may be scans into the queue by type and size, the first 20 of a
    /// message, and queues for the index the messages with a file whose text
    /// was not read before.
    #[test]
    fn stored_attachments_that_may_be_scans_wait() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "foreign_keys", true).unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("CREATE TABLE scan")).unwrap();
        for script in &MIGRATIONS[..version] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", version as u32).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        /// Type, file name, size, whether it waits (and is checked for text
        /// first), and whether its message is indexed again.
        type Row = (&'static str, Option<&'static str>, i64, Option<bool>, bool);
        let rows: [Row; 13] = [
            ("image/jpeg", None, 50_000, Some(false), false),
            ("image/png", Some("logo.png"), 9_000, None, false),
            ("image/tiff", Some("huge.tif"), 40 << 20, None, false),
            ("image/svg+xml", Some("a.svg"), 50_000, None, false),
            ("application/octet-stream", Some("IMG_1.HEIC"), 50_000, Some(false), false),
            ("application/pdf", None, 900, Some(true), false),
            ("application/octet-stream", Some("Scan.PDF"), 900, Some(true), false),
            ("application/msword", None, 900, None, true),
            ("application/octet-stream", Some("Prices.XLS"), 900, None, true),
            ("application/zip", Some("all.zip"), 900, None, true),
            ("application/octet-stream", Some("Plan.key"), 900, None, true),
            (
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                Some("a.docx"),
                900,
                None,
                false,
            ),
            ("text/plain", Some("a.txt"), 50_000, None, false),
        ];
        let message = |id: i64| {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, date, size, indexed)
                 VALUES (?1, 1, ?2, ?3, 1, ?1 * 10, 1, 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x")],
            )
            .unwrap();
        };
        let attach = |id: i64, ord: i64, mime: &str, name: Option<&str>, size: i64| {
            conn.execute(
                "INSERT INTO attachment (message_id, ord, filename, mime, size) VALUES (?1, ?2, ?3, ?4, ?5)",
                rusqlite::params![id, ord, name, mime, size],
            )
            .unwrap();
        };
        for (id, (mime, name, size, _, _)) in (1i64..).zip(rows) {
            message(id);
            attach(id, 0, mime, name, size);
        }
        message(100);
        for ord in 0..30 {
            attach(100, ord, if ord == 0 { "text/plain" } else { "image/jpeg" }, None, 50_000);
        }
        migrate(&mut conn).unwrap();
        for (id, row) in (1i64..).zip(rows) {
            let waits: Option<(bool, i64)> = conn
                .query_row("SELECT check_text, date FROM scan WHERE message_id = ?1 AND done = 0", [id], |r| {
                    Ok((r.get(0)?, r.get(1)?))
                })
                .optional()
                .unwrap();
            assert_eq!(waits, row.3.map(|check_text| (check_text, id * 10)), "{row:?}");
            let indexed: bool =
                conn.query_row("SELECT indexed FROM message WHERE id = ?1", [id], |r| r.get(0)).unwrap();
            assert_eq!(indexed, !row.4, "{row:?}");
        }
        let many: (i64, i64) = conn
            .query_row("SELECT count(*), max(ord) FROM scan WHERE message_id = 100", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!(many, (20, 20));
    }

    /// Migration 42 marks the encrypted messages stored before it by the
    /// attachment their encrypted body was listed as.
    #[test]
    fn stored_encrypted_messages_are_marked() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..41] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 41).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        for (id, mime) in [(1, "application/pgp-encrypted"), (2, "Application/PKCS7-MIME"), (3, "application/pdf")] {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, subject, preview, size)
                 VALUES (?1, 1, ?2, ?3, 1, '', '', 1)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x")],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO attachment (message_id, ord, mime, size) VALUES (?1, 0, ?2, 1)",
                rusqlite::params![id, mime],
            )
            .unwrap();
        }
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let marked: Vec<i64> = conn
            .prepare("SELECT id FROM message WHERE encrypted = 1 ORDER BY id")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(marked, vec![1, 2]);
    }

    /// Migration 41 gives every key stored before it the one address it was
    /// learned for.
    #[test]
    fn stored_pgp_keys_keep_their_address() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..40] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 40).unwrap();
        conn.execute(
            "INSERT INTO pgp_key (fingerprint, email, key, source, first_seen)
             VALUES ('FA', 'anna@petrova.example', x'01', 'autocrypt', 5)",
            [],
        )
        .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let row: (String, String, String, i64) = conn
            .query_row("SELECT fingerprint, email, source, first_seen FROM pgp_key_address", [], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .unwrap();
        assert_eq!(row, ("FA".to_string(), "anna@petrova.example".to_string(), "autocrypt".to_string(), 5));
    }

    /// Migration 21 strips invisible padding from previews stored before it
    /// and leaves other previews as they were.
    #[test]
    fn stored_previews_lose_their_padding() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..20] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 20).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        let previews =
            ["&zwnj; &zwnj; &zwnj; &zwnj;", "Alert \u{200C} \u{200C} \u{34F}\u{200C} Dear customer", "Tom &amp; Jerry"];
        for (id, preview) in previews.iter().enumerate() {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size, preview, system_search)
                 VALUES (?1, 1, ?2, ?3, 1, 1, ?4, 1)",
                rusqlite::params![id as i64 + 1, vec![id as u8], format!("{id}@x"), preview],
            )
            .unwrap();
        }
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let mut stmt = conn.prepare("SELECT preview, system_search FROM message ORDER BY id").unwrap();
        let rows: Vec<(String, u32)> =
            stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?))).unwrap().map(|row| row.unwrap()).collect();
        assert_eq!(
            rows,
            vec![(String::new(), 0), ("Alert Dear customer".to_string(), 0), ("Tom &amp; Jerry".to_string(), 1)]
        );
    }

    /// Migration 49 has the system's search drop encrypted messages listed
    /// before it, which wait again, and leaves other mail listed. Removal
    /// notes already there stay.
    #[test]
    fn encrypted_mail_is_listed_anew_in_the_systems_search() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..48] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 48).unwrap();
        conn.execute("INSERT INTO account (id, email) VALUES (1, 'me@example.com')", []).unwrap();
        conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
        // 4 is noted already, 9 is a deleted message's note.
        conn.execute("INSERT INTO system_search_removed (message_id) VALUES (4), (9)", []).unwrap();
        for (id, encrypted, listed) in [(1, 1, 1), (2, 1, 0), (3, 0, 1), (4, 1, 1)] {
            conn.execute(
                "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size, encrypted, system_search)
                 VALUES (?1, 1, ?2, ?3, 1, 1, ?4, ?5)",
                rusqlite::params![id, vec![id as u8], format!("{id}@x"), encrypted, listed],
            )
            .unwrap();
        }
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let numbers = |sql: &str| -> Vec<i64> {
            let mut stmt = conn.prepare(sql).unwrap();
            let rows = stmt.query_map([], |row| row.get(0)).unwrap().map(|row| row.unwrap()).collect();
            rows
        };
        assert_eq!(numbers("SELECT system_search FROM message ORDER BY id"), vec![0, 0, 1, 0]);
        assert_eq!(numbers("SELECT message_id FROM system_search_removed ORDER BY message_id"), vec![1, 4, 9]);
    }

    /// Migration 20 fills the sidebar's counters from the copies stored
    /// before it, and a recount afterwards finds nothing to repair.
    #[test]
    fn sidebar_counts_are_filled_from_existing_copies() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..19] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 19).unwrap();
        conn.execute_batch(
            "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
             INSERT INTO mailbox (id, account_id, name, role) VALUES
                 (1, 1, 'INBOX', 'inbox'), (2, 1, 'All', 'all'), (3, 1, 'Trash', 'trash'), (4, 1, 'Label', NULL);
             INSERT INTO thread (id, account_id) VALUES (1, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                 (1, 1, x'01', 'a@x', 1, 1), (2, 1, x'02', 'b@x', 1, 1), (3, 1, x'03', 'c@x', 1, 1);
             INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES
                 (1, 1, 1, 2), (2, 1, 1, 3), (4, 1, 1, 0), (2, 2, 2, 1), (3, 1, 3, 2);",
        )
        .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let counts = |sql: &str| -> Vec<(String, u32, u32)> {
            let mut stmt = conn.prepare(sql).unwrap();
            let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?))).unwrap();
            rows.collect::<rusqlite::Result<Vec<_>>>().unwrap()
        };
        let kind = |name: &str, total: u32, unread: u32| (name.to_string(), total, unread);
        assert_eq!(
            counts("SELECT kind, total, unread FROM smart_count ORDER BY kind"),
            vec![
                kind("archive", 2, 0),
                kind("drafts", 0, 0),
                kind("flagged", 1, 1),
                kind("inbox", 1, 1),
                kind("junk", 0, 0),
                kind("sent", 0, 0),
                kind("trash", 1, 1),
            ]
        );
        assert_eq!(
            counts("SELECT CAST(mailbox_id AS TEXT), total, unread FROM mailbox_count ORDER BY mailbox_id"),
            vec![kind("1", 1, 1), kind("2", 2, 0), kind("3", 1, 1), kind("4", 1, 1)]
        );
    }

    /// Migration 25 gives drafts saved before it a revision; one that was
    /// still waiting for upload is uploaded and acknowledged afterwards, and
    /// one already on the server stays clean.
    #[test]
    fn drafts_saved_before_revisions_still_upload() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..24] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 24).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                 INSERT INTO draft (id, account_id, subject, updated_at, message_id, dirty) VALUES
                     (1, 1, 'Waiting', 100, 'rimu-draft-a@example.com', 1),
                     (2, 1, 'Uploaded', 100, 'rimu-draft-b@example.com', 0);",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let account = crate::AccountId(1);
        let pending = store.drafts_to_upload(account).unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!((pending[0].id, pending[0].message_id.as_str()), (crate::DraftId(1), "rimu-draft-a@example.com"));
        assert!(store.mark_draft_uploaded(pending[0].id, pending[0].revision).unwrap());
        assert!(store.drafts_to_upload(account).unwrap().is_empty());
        assert_eq!(store.drafts().unwrap()[0].updated_at, 100, "the save time is kept for display");
    }

    /// Migration 26 adds a column with NULL in every existing action: one
    /// queued before it is still due and is checked against the UIDVALIDITY
    /// stored for its mailbox.
    #[test]
    fn actions_queued_before_their_uidvalidity_was_recorded_still_replay() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..25] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 25).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                 INSERT INTO mailbox (id, account_id, name, uidvalidity) VALUES (1, 1, 'INBOX', 9);
                 INSERT INTO thread (id, account_id) VALUES (1, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size)
                     VALUES (1, 1, x'00', 'a@x', 1, 3);
                 INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES (1, 5, 1, 1);
                 INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, add_flags, not_before)
                     VALUES (1, 1, 'set_flags', 1, 5, 1, 0, 1, 0);",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let due = store.due_actions(crate::AccountId(1), 0).unwrap();
        assert_eq!((due.len(), due[0].uidvalidity), (1, None));
        match store.action_to_send(&due[0]).unwrap() {
            crate::ToSend::Ready(target) => assert_eq!((target.uid, target.uidvalidity), (5, Some(9))),
            other => panic!("{other:?}"),
        }
        store.complete_action(due[0].id, None).unwrap();
        assert!(store.due_actions(crate::AccountId(1), 0).unwrap().is_empty());
    }

    /// Migration 28 adds the account label empty: an account saved before it
    /// keeps its display name and is still shown by that name.
    #[test]
    fn accounts_saved_before_labels_keep_their_name() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..27] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 27).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES
                     (1, 'me@example.com', 'Gleb'), (2, 'bare@example.com', '');",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let accounts = store.accounts().unwrap();
        assert_eq!((accounts[0].label.as_str(), accounts[0].display_name.as_str()), ("", "Gleb"));
        assert_eq!((accounts[0].shown_name(), accounts[1].shown_name()), ("Gleb", "bare@example.com"));
    }

    /// Migration 33 adds the empty `invite_answer` table to a database of
    /// version 32, keyed by account, UID and instance.
    #[test]
    fn invite_answers_are_added_empty() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..32] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 32).unwrap();
        conn.execute_batch("INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');")
            .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let rows: i64 = conn.query_row("SELECT COUNT(*) FROM invite_answer", [], |row| row.get(0)).unwrap();
        assert_eq!(rows, 0);
        conn.execute_batch(
            "INSERT INTO invite_answer (account_id, uid, sequence, answer, answered_at) VALUES (1, 'u', 0, 0, 0);",
        )
        .unwrap();
        let instance: String = conn.query_row("SELECT recurrence_id FROM invite_answer", [], |row| row.get(0)).unwrap();
        assert_eq!(instance, "", "the whole event by default");
        assert!(conn
            .execute_batch(
                "INSERT INTO invite_answer (account_id, uid, sequence, answer, answered_at) VALUES (1, 'u', 1, 1, 1);"
            )
            .is_err());
    }

    /// Migration 34 adds an empty `delimiter` to the mailboxes stored
    /// before it; the next sync's listing fills it in.
    #[test]
    fn mailboxes_get_an_unknown_delimiter() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..33] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 33).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO mailbox (id, account_id, name, role) VALUES (1, 1, 'INBOX', 'inbox'), (2, 1, 'Work', NULL);",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let mailboxes = store.mailboxes(crate::AccountId(1)).unwrap();
        assert_eq!(
            mailboxes.iter().map(|m| (m.name.as_str(), m.delimiter)).collect::<Vec<_>>(),
            [("INBOX", None), ("Work", None)]
        );
        assert_eq!(store.account_delimiter(crate::AccountId(1)).unwrap(), None);
    }

    /// Actions queued or done before migration 60 belong to no batch and are
    /// sent, undone and reversed one by one as before.
    #[test]
    fn older_actions_belong_to_no_batch() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..55] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 55).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO mailbox (id, account_id, name, role) VALUES (1, 1, 'INBOX', 'inbox');
                 INSERT INTO thread (id, account_id) VALUES (1, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', 'a@x', 1, 1), (2, 1, x'02', 'b@x', 1, 1);
                 INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES (1, 1, 1, 1), (1, 2, 2, 1);
                 INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, add_flags,
                                     not_before, state) VALUES
                     (1, 1, 'set_flags', 1, 1, 1, 0, 1, 0, 'pending'), (2, 1, 'set_flags', 1, 2, 2, 0, 1, 0, 'done');",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let due = store.due_actions(crate::AccountId(1), 0).unwrap();
        assert_eq!(due.iter().map(|a| (a.id.0, a.batch)).collect::<Vec<_>>(), [(1, None)]);
        assert!(store.undo_action(crate::ActionId(1)).unwrap());
        assert!(store.reverse_action(crate::ActionId(2), 0).unwrap().is_some());
        assert_eq!(store.mailbox_counts(crate::MailboxId(1)).unwrap(), (2, 2));
    }

    /// Migration 35 keeps every mailbox row, copy, counter, queued action,
    /// rule target, trigger and index as it was, and starts the id floor at
    /// the highest stored id: the next mailbox gets an id above it even after
    /// that mailbox is deleted, and an insert that does not ask for a fresh
    /// id is refused once it would reuse one.
    #[test]
    fn mailbox_ids_stay_and_are_not_reused_after_the_upgrade() {
        let dir = tempfile::tempdir().unwrap();
        let schema = |conn: &Connection| -> Vec<(String, String)> {
            let mut stmt = conn
                .prepare("SELECT name, sql FROM sqlite_master WHERE type IN ('trigger', 'index') AND sql IS NOT NULL ORDER BY name")
                .unwrap();
            let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?))).unwrap();
            rows.collect::<rusqlite::Result<Vec<_>>>().unwrap()
        };
        let snapshot = |conn: &Connection| -> Vec<String> {
            let mut out = Vec::new();
            for sql in [
                "SELECT id || ':' || name || ':' || IFNULL(role, '') FROM mailbox ORDER BY id",
                "SELECT mailbox_id || ':' || uid || ':' || message_id || ':' || flags FROM mailbox_message ORDER BY 1",
                "SELECT mailbox_id || ':' || total || ':' || unread FROM mailbox_count ORDER BY mailbox_id",
                "SELECT kind || ':' || total || ':' || unread FROM smart_count ORDER BY kind",
                "SELECT id || ':' || mailbox_id || ':' || IFNULL(dest_mailbox_id, '') FROM action ORDER BY id",
                "SELECT rule_id || ':' || ord || ':' || IFNULL(mailbox_id, '') FROM rule_action ORDER BY 1",
            ] {
                let mut stmt = conn.prepare(sql).unwrap();
                let rows = stmt.query_map([], |row| row.get::<_, String>(0)).unwrap();
                out.extend(rows.map(|row| row.unwrap()));
            }
            out
        };
        let (before, triggers_before) = {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..34] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 34).unwrap();
            conn.pragma_update(None, "foreign_keys", true).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO mailbox (id, account_id, name, role, delimiter) VALUES
                     (1, 1, 'INBOX', 'inbox', '/'), (2, 1, 'Work', NULL, '/'), (7, 1, 'Work/Later', NULL, '/');
                 INSERT INTO thread (id, account_id) VALUES (1, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', 'a@x', 1, 1), (2, 1, x'02', 'b@x', 1, 1);
                 INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES
                     (1, 1, 1, 0), (7, 1, 1, 0), (7, 2, 2, 1), (2, 3, 2, 1);
                 INSERT INTO action (id, account_id, kind, mailbox_id, dest_mailbox_id, uid, message_id, prev_flags,
                                     add_flags, not_before)
                     VALUES (1, 1, 'move', 1, 7, 1, 1, 0, 0, 0);
                 INSERT INTO rule (id, account_id, name, match_mode, position) VALUES (1, 1, 'File', 'all', 0);
                 INSERT INTO rule_action (rule_id, ord, kind, mailbox_id) VALUES (1, 0, 'move_to', 7);",
            )
            .unwrap();
            let triggers_before = schema(&conn);
            let before = snapshot(&conn);
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
            assert_eq!(snapshot(&conn), before, "every row as it was");
            let mut after = schema(&conn);
            let added = [
                "mailbox_id_issued",
                "account_id_issued",
                "message_by_header_id",
                "draft_copy_by_draft",
                "message_marks_waiting",
                "message_sent_marks",
                "action_by_batch",
                "action_by_message",
                "draft_by_key",
                "left_draft_by_key",
                "outbox_by_key",
                "draft_gets_key",
                "left_draft_gets_key",
                "outbox_gets_key",
                "draft_file_added",
                "draft_file_changed",
                "draft_file_removed",
                "left_draft_file_added",
                "left_draft_file_changed",
                "left_draft_file_removed",
                "template_file_added",
                "template_file_changed",
                "template_file_removed",
                "rule_by_key",
                "rule_gets_key",
                "rule_condition_added",
                "rule_condition_changed",
                "rule_condition_removed",
                "rule_action_added",
                "rule_action_changed",
                "rule_action_removed",
                "rule_folder_renamed",
                "snooze_by_key",
                "snooze_gets_key",
                "waiting_snooze_by_key",
                "waiting_snooze_gets_key",
                "scan_waiting",
                "scan_by_text",
                "recognized_text_unused",
                "attachment_inline_by_size",
                "waiting_snooze_by_account",
                "waiting_snooze_message_by_snooze",
                "waiting_draft_link_by_message",
                "kept_file_by_size",
                "stale_index_keywords",
                "stale_index_message_deleted",
                "message_encryption_unknown",
                "message_may_show_inside",
                "message_uncounted",
                "message_person_by_mailbox",
                "mailbox_no_longer_drafts",
                "message_sent_as",
                "template_by_key",
            ];
            after.retain(|(name, _)| !added.contains(&name.as_str()));
            assert_eq!(after, triggers_before, "every trigger and index as it was");
            let floor: i64 = conn.query_row("SELECT id FROM mailbox_id_floor", [], |row| row.get(0)).unwrap();
            assert_eq!(floor, 7);
            (before, triggers_before)
        };
        assert!(!before.is_empty() && !triggers_before.is_empty());

        let store = crate::Store::open(dir.path()).unwrap();
        let account = crate::AccountId(1);
        assert_eq!(store.recount_counts().unwrap(), 0, "the counters agree with a count from scratch");
        assert_eq!(store.mailbox_counts(crate::MailboxId(7)).unwrap(), (2, 1));
        store.undo_action(crate::ActionId(1)).unwrap();
        assert_eq!(store.retire_mailboxes(&[crate::MailboxId(7)]).unwrap(), [crate::MailboxId(7)]);
        let next = store.upsert_listed_mailbox(account, "Work/Later", None, Some('/')).unwrap();
        assert_eq!(next, crate::MailboxId(8), "above the deleted 7, not 7 again");
        assert_eq!(store.recount_counts().unwrap(), 0);

        // An insert that leaves the id to SQLite would get 8 again here.
        store.retire_mailboxes(&[next]).unwrap();
        let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
        let reused = conn.execute("INSERT INTO mailbox (account_id, name) VALUES (1, 'Plain')", []);
        assert!(reused.unwrap_err().to_string().contains("mailbox id issued before"));
        conn.execute("INSERT INTO mailbox (id, account_id, name) VALUES (9, 1, 'Plain')", []).unwrap();
        let floor: i64 = conn.query_row("SELECT id FROM mailbox_id_floor", [], |row| row.get(0)).unwrap();
        assert_eq!(floor, 9);
    }

    /// A version-35 store with accounts 1, 2 and 5 upgrades with every row
    /// that hangs off an account as it was (migration 0036); the floor is the
    /// highest account id, the next account gets 6 even once 5 is removed,
    /// and an insert that does not ask for a fresh id is refused once it
    /// would reuse one.
    #[test]
    fn account_ids_stay_and_are_not_reused_after_the_upgrade() {
        let dir = tempfile::tempdir().unwrap();
        let snapshot = |conn: &Connection| -> Vec<String> {
            let mut out = Vec::new();
            for sql in [
                "SELECT id || ':' || email FROM account ORDER BY id",
                "SELECT id || ':' || account_id || ':' || name FROM mailbox ORDER BY id",
                "SELECT id || ':' || account_id FROM thread ORDER BY id",
                "SELECT id || ':' || account_id || ':' || message_id FROM message ORDER BY id",
                "SELECT account_id || ':' || ref || ':' || thread_id FROM thread_ref ORDER BY 1",
                "SELECT mailbox_id || ':' || uid || ':' || message_id FROM mailbox_message ORDER BY 1",
                "SELECT mailbox_id || ':' || total || ':' || unread FROM mailbox_count ORDER BY mailbox_id",
                "SELECT id || ':' || account_id || ':' || mailbox_id FROM action ORDER BY id",
                "SELECT id || ':' || account_id || ':' || subject FROM outbox ORDER BY id",
                "SELECT account_id || ':' || email FROM address ORDER BY 1",
                "SELECT account_id || ':' || email FROM account_address ORDER BY 1",
                "SELECT id || ':' || account_id || ':' || subject FROM draft ORDER BY id",
                "SELECT account_id || ':' || message_id FROM draft_tombstone ORDER BY 1",
                "SELECT id || ':' || account_id || ':' || name FROM rule ORDER BY id",
                "SELECT rule_id || ':' || ord || ':' || IFNULL(mailbox_id, '') FROM rule_action ORDER BY 1",
                "SELECT account_id || ':' || uid || ':' || answer FROM invite_answer ORDER BY 1",
            ] {
                let mut stmt = conn.prepare(sql).unwrap();
                let rows = stmt.query_map([], |row| row.get::<_, String>(0)).unwrap();
                out.extend(rows.map(|row| row.unwrap()));
            }
            out
        };
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..35] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 35).unwrap();
            conn.pragma_update(None, "foreign_keys", true).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES
                     (1, 'a@example.com', 'A'), (2, 'b@example.com', 'B'), (5, 'e@example.com', 'E');
                 INSERT INTO mailbox (id, account_id, name, role, delimiter) VALUES
                     (1, 1, 'INBOX', 'inbox', '/'), (2, 2, 'INBOX', 'inbox', '/'), (3, 5, 'INBOX', 'inbox', '/');
                 INSERT INTO thread (id, account_id) VALUES (1, 1), (2, 5);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', 'a@x', 1, 1), (2, 5, x'02', 'e@x', 2, 1);
                 INSERT INTO thread_ref (account_id, ref, thread_id) VALUES (1, 'a@x', 1), (5, 'e@x', 2);
                 INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES (1, 1, 1, 0), (3, 1, 2, 0);
                 INSERT INTO action (id, account_id, kind, mailbox_id, dest_mailbox_id, uid, message_id, prev_flags,
                                     add_flags, not_before)
                     VALUES (1, 5, 'flags', 3, NULL, 1, 2, 0, 1, 0);
                 INSERT INTO outbox (id, account_id, content_hash, mail_from, rcpt_to, subject, not_before)
                     VALUES (1, 5, x'03', 'e@example.com', 'x@example.com', 'Out', 0);
                 INSERT INTO address (account_id, email, name) VALUES (2, 'x@example.com', 'X');
                 INSERT INTO account_address (account_id, email, display_name) VALUES (5, 'alias@example.com', 'E');
                 INSERT INTO draft (id, account_id, subject, updated_at) VALUES (1, 5, 'Draft', 0);
                 INSERT INTO draft_tombstone (account_id, message_id) VALUES (2, 'gone@x');
                 INSERT INTO rule (id, account_id, name, match_mode, position) VALUES (1, 5, 'File', 'all', 0);
                 INSERT INTO rule_action (rule_id, ord, kind, mailbox_id) VALUES (1, 0, 'move_to', 3);
                 INSERT INTO invite_answer (account_id, uid, sequence, answer, answered_at)
                     VALUES (5, 'event', 0, 0, 0);",
            )
            .unwrap();
            let before = snapshot(&conn);
            assert_eq!(before.len(), 26, "{before:?}");
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
            assert_eq!(snapshot(&conn), before, "every row as it was");
            let floor: i64 = conn.query_row("SELECT id FROM account_id_floor", [], |row| row.get(0)).unwrap();
            assert_eq!(floor, 5);
        }

        let store = crate::Store::open(dir.path()).unwrap();
        assert_eq!(store.recount_counts().unwrap(), 0, "the counters agree with a count from scratch");
        assert_eq!(store.sender_addresses(crate::AccountId(5)).unwrap().len(), 2);
        store.remove_account(crate::AccountId(5)).unwrap();
        let next = store.add_account("f@example.com", "F").unwrap();
        assert_eq!(next, crate::AccountId(6), "above the removed 5, not 5 again");

        // An insert that leaves the id to SQLite would get 6 again here.
        store.remove_account(next).unwrap();
        let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
        let reused = conn.execute("INSERT INTO account (email) VALUES ('plain@example.com')", []);
        assert!(reused.unwrap_err().to_string().contains("account id issued before"));
        let below = conn.execute("INSERT INTO account (id, email) VALUES (3, 'plain@example.com')", []);
        assert!(below.unwrap_err().to_string().contains("account id issued before"));
        conn.execute("INSERT INTO account (id, email) VALUES (7, 'plain@example.com')", []).unwrap();
        let floor: i64 = conn.query_row("SELECT id FROM account_id_floor", [], |row| row.get(0)).unwrap();
        assert_eq!(floor, 7);
    }

    /// People keep their names, and every message waits to be counted again.
    #[test]
    fn contacts_are_counted_again_after_the_upgrade() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..93] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 93).unwrap();
        conn.execute_batch(
            "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
             INSERT INTO thread (id, account_id) VALUES (1, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES (1, 1, x'01', 'a', 1, 1);
             INSERT INTO address (account_id, email, name, received, sent, last_seen) VALUES
                 (1, 'anna@example.com', 'Anna', 3, 2, 50), (1, 'r\u{e9}mi@example.com', 'R', 1, 0, 60);",
        )
        .unwrap();
        migrate(&mut conn).unwrap();
        let mut stmt = conn
            .prepare("SELECT mailbox || ' ' || email || ' ' || lowered || ' ' || name || ' ' || received || sent || last_seen FROM address")
            .unwrap();
        let rows = stmt.query_map([], |row| row.get::<_, String>(0)).unwrap().map(|row| row.unwrap());
        assert_eq!(rows.collect::<Vec<_>>(), ["anna@example.com anna@example.com anna@example.com Anna 000"]);
        let waiting: i64 =
            conn.query_row("SELECT count(*) FROM message WHERE counted = 0", [], |row| row.get(0)).unwrap();
        assert_eq!(waiting, 1);
    }

    #[test]
    fn refuses_a_newer_schema() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "user_version", 999).unwrap();
        assert!(matches!(migrate(&mut conn), Err(StoreError::SchemaTooNew { found: 999, .. })));
    }

    /// A fresh database has the template table, with a unique name key.
    #[test]
    fn a_fresh_database_has_the_template_table() {
        let mut conn = Connection::open_in_memory().unwrap();
        migrate(&mut conn).unwrap();
        conn.execute("INSERT INTO template (name, name_key, markdown) VALUES ('A', 'a', 'x')", []).unwrap();
        let subject: String = conn.query_row("SELECT subject FROM template", [], |row| row.get(0)).unwrap();
        assert_eq!(subject, "", "the subject defaults to empty");
        let again = conn.execute("INSERT INTO template (name, name_key, markdown) VALUES ('a', 'a', 'y')", []);
        assert!(again.is_err(), "a second template with the same key is refused");
    }

    /// A version-36 store upgrades to the template table and keeps its rows.
    #[test]
    fn an_older_database_gains_the_template_table() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..36] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 36).unwrap();
            conn.execute_batch("INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');")
                .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        assert!(store.templates().unwrap().is_empty());
        assert_eq!(store.accounts().unwrap().len(), 1);
    }

    /// A version-37 store with templates upgrades to the template file table,
    /// keeps its templates and deletes file rows together with a template.
    #[test]
    fn templates_saved_before_files_keep_their_rows() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..37] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 37).unwrap();
            conn.execute_batch(
                "INSERT INTO template (id, name, name_key, subject, markdown) VALUES
                     (1, 'Thanks', 'thanks', 'Re', 'Thank you'), (2, 'Hi', 'hi', '', 'Hello');",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let templates = store.templates().unwrap();
        assert_eq!(templates.iter().map(|t| t.name.as_str()).collect::<Vec<_>>(), ["Hi", "Thanks"]);
        assert!(templates.iter().all(|t| t.files.is_empty()));
        assert!(dir.path().join("template-files").is_dir());
    }

    /// Templates saved before the permanent keys get one each, which their
    /// files name.
    #[test]
    fn templates_saved_before_the_permanent_keys_get_them() {
        let mut conn = Connection::open_in_memory().unwrap();
        for script in &MIGRATIONS[..38] {
            conn.execute_batch(script).unwrap();
        }
        conn.pragma_update(None, "user_version", 38).unwrap();
        conn.execute_batch(
            "INSERT INTO template (id, name, name_key, markdown) VALUES (1, 'A', 'a', ''), (2, 'B', 'b', '');
             INSERT INTO template_file (template_id, position, filename, mime, size, key)
                 VALUES (1, 0, 'a', '', 1, 'aa'), (2, 0, 'b', '', 1, 'bb'), (1, 1, 'c', '', 1, 'cc');",
        )
        .unwrap();
        migrate(&mut conn).unwrap();
        let count = |sql: &str| conn.query_row(sql, [], |row| row.get::<_, i64>(0)).unwrap();
        assert_eq!(count("SELECT count(DISTINCT key) FROM template WHERE length(key) = 32"), 2);
        let named =
            "SELECT count(*) FROM template_file f JOIN template t ON t.id = f.template_id AND t.key = f.template_key";
        assert_eq!(count(named), 3);
    }

    /// A version-38 store with a saved draft upgrades to the signature choice
    /// column: the draft keeps its rows and has made no choice.
    #[test]
    fn drafts_saved_before_the_signature_choice_have_none() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..38] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 38).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO draft (id, account_id, subject, updated_at) VALUES (1, 1, 'Old', 0);",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let draft = store.draft(crate::DraftId(1)).unwrap();
        assert_eq!((draft.subject.as_str(), draft.adds_signature), ("Old", None));
    }

    /// A version-42 store with a draft that has an attachment upgrades to the
    /// "reduce file size" column: the attachment keeps its row and is sent as it is.
    #[test]
    fn attachments_saved_before_reduce_file_size_are_not_reduced() {
        let dir = tempfile::tempdir().unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..42] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", 42).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO draft (id, account_id, subject, updated_at) VALUES (1, 1, 'Old', 0);
                 INSERT INTO draft_attachment (draft_id, ord, filename, mime, content_hash)
                     VALUES (1, 0, 'a.png', 'image/png', zeroblob(32));",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
        let (filename, reduce): (String, bool) = conn
            .query_row("SELECT filename, reduce_file_size FROM draft_attachment WHERE draft_id = 1", [], |row| {
                Ok((row.get(0)?, row.get(1)?))
            })
            .unwrap();
        assert_eq!((filename.as_str(), reduce), ("a.png", false));
    }

    /// Every account stored before the column that says how its IMAP server
    /// is encrypted keeps TLS from the first byte, whatever its port.
    #[test]
    fn accounts_saved_before_starttls_keep_tls() {
        let dir = tempfile::tempdir().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN imap_security")).unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..version] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", version as u32).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, imap_host, imap_port) VALUES
                     (1, 'a@example.com', 'imap.example.com', 993), (2, 'b@example.com', 'imap.example.com', 143),
                     (3, 'c@example.com', NULL, NULL);",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        for account in store.accounts().unwrap() {
            assert_eq!(account.imap_security, crate::ImapSecurity::Tls, "{}", account.email);
        }
    }

    /// Mail queued before the marks upgrades to mail that marks nothing, and
    /// every mailbox has its flags read once more, for the forwarded keyword.
    #[test]
    fn mail_queued_before_the_marks_marks_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN sent_marks")).unwrap();
        {
            let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            for script in &MIGRATIONS[..version] {
                conn.execute_batch(script).unwrap();
            }
            conn.pragma_update(None, "user_version", version as u32).unwrap();
            conn.execute_batch(
                "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
                 INSERT INTO mailbox (id, account_id, name, uidvalidity, uidnext, highestmodseq)
                     VALUES (1, 1, 'INBOX', 1, 9, 500);
                 INSERT INTO outbox (id, account_id, content_hash, mail_from, rcpt_to, not_before, thread_anchor)
                     VALUES (1, 1, zeroblob(32), 'me@example.com', 'anna@example.com', 0, 'a@x');",
            )
            .unwrap();
            assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        }
        let store = crate::Store::open(dir.path()).unwrap();
        let queued = store.outgoing(crate::OutboxId(1)).unwrap().unwrap();
        assert_eq!((queued.thread_anchor.as_deref(), queued.marks), (Some("a@x"), None));
        let inbox = store.mailbox(crate::MailboxId(1)).unwrap();
        assert_eq!((inbox.uidvalidity, inbox.uidnext, inbox.highestmodseq), (Some(1), Some(9), None));
    }
    /// Of the messages stored before it was stored with them whether they are
    /// encrypted, only the marked ones are known.
    #[test]
    fn unmarked_messages_of_an_earlier_version_are_not_known_to_be_plain() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN encryption_known")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute_batch(
            "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
             INSERT INTO thread (id, account_id) VALUES (1, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size, encrypted) VALUES
                 (1, 1, x'01', '1@x', 1, 1, 1), (2, 1, x'02', '2@x', 1, 1, 0);",
        )
        .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let sql = "SELECT group_concat(id) FROM message WHERE encryption_known = 0";
        assert_eq!(conn.query_row(sql, [], |row| row.get::<_, String>(0)).unwrap(), "2");
    }

    /// What an earlier version wrote for an encrypted message it could not read
    /// was stored as read from it. Such a row is not known; one that has an
    /// outer subject, or says what is inside, was read and stays known.
    #[test]
    fn a_stand_in_of_an_earlier_version_is_not_known() {
        let mut conn = Connection::open_in_memory().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN outside_only")).unwrap() + 1;
        migrate_to(&conn, version as u32);
        conn.execute_batch(
            "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
             INSERT INTO thread (id, account_id) VALUES (1, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size,
                                  encrypted, encryption_known, outside_only, subject, preview) VALUES
                 (1, 1, x'01', '1@x', 1, 1, 1, 1, 1, '', 'Encrypted message'),
                 (2, 1, x'02', '2@x', 1, 1, 1, 1, 0, '', 'Encrypted message'),
                 (3, 1, x'03', '3@x', 1, 1, 1, 1, 1, '...', 'Encrypted message'),
                 (4, 1, x'04', '4@x', 1, 1, 1, 1, 0, '', 'What is inside'),
                 (5, 1, x'05', '5@x', 1, 1, 0, 1, 1, '', 'Encrypted message');",
        )
        .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let sql = "SELECT group_concat(id) FROM (SELECT id FROM message WHERE encryption_known = 0 ORDER BY id)";
        assert_eq!(conn.query_row(sql, [], |row| row.get::<_, Option<String>>(0)).unwrap().as_deref(), Some("1,2"));
    }

    /// The doubt an earlier version kept in the error text is kept.
    #[test]
    fn mail_in_doubt_before_the_upgrade_stays_in_doubt() {
        let dir = tempfile::tempdir().unwrap();
        let version = MIGRATIONS.iter().position(|script| script.contains("ADD COLUMN delivery_doubt")).unwrap();
        let mut conn = Connection::open(dir.path().join("rimu.db")).unwrap();
        migrate_to(&conn, version as u32);
        conn.execute_batch(
            "INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me');
             INSERT INTO outbox (id, account_id, content_hash, mail_from, rcpt_to, not_before, state, last_error) VALUES
                 (1, 1, zeroblob(32), 'me@example.com', 'a@x.io', 0, 'queued', NULL),
                 (2, 1, zeroblob(32), 'me@example.com', 'a@x.io', 0, 'failed', '550 no'),
                 (3, 1, zeroblob(32), 'me@example.com', 'a@x.io', 0, 'failed',
                  'May have been delivered; check Sent before retrying. No answer'),
                 (4, 1, zeroblob(32), 'me@example.com', 'a@x.io', 0, 'queued',
                  'May have been delivered; check Sent before retrying.'),
                 (5, 1, zeroblob(32), 'me@example.com', 'a@x.io', 0, 'sending', NULL);",
        )
        .unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        drop(conn);
        let store = crate::Store::open(dir.path()).unwrap();
        let doubted = (1..=5).filter(|id| {
            store.outgoing(crate::OutboxId(*id)).unwrap().unwrap().delivery_doubt().is_some_and(|text| {
                assert!(text.starts_with(crate::MAY_HAVE_BEEN_DELIVERED), "{text}");
                true
            })
        });
        assert_eq!(doubted.collect::<Vec<_>>(), [3, 4, 5]);
        assert_eq!(store.recover_interrupted_outgoing(crate::AccountId(1)).unwrap(), 1, "the one being sent");
    }

    /// Earlier versions looked for the copy a move made and kept what they had
    /// found, or not found, in several ways. None of it is a name the server
    /// gave: an undo that waited is given up and told, one of a finished move is
    /// too late, and a copy that may be another client's stays.
    #[test]
    fn an_undo_from_before_the_upgrade_needs_a_copy_the_server_named() {
        let before = |change: &str| MIGRATIONS.iter().position(|script| script.contains(change)).unwrap();
        // Without the action an opposite reverses, without what the first
        // reading showed, and with it.
        for version in ["ADD COLUMN reverses", "ADD COLUMN made ", "DROP COLUMN made"].map(before) {
            for found in ["NULL", "4"] {
                let case = format!("version {version}, found: {found}");
                let dir = tempfile::tempdir().unwrap();
                let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
                migrate_to(&conn, version as u32);
                // Two messages were moved from the Inbox to Archive, where a
                // copy of each is; the first one's undo waits.
                conn.execute_batch(&format!(
                    "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                     INSERT INTO mailbox (id, account_id, name, uidvalidity, read_at) VALUES
                         (1, 1, 'INBOX', 1, 10), (2, 1, 'Archive', 1, 10);
                     INSERT INTO thread (id, account_id) VALUES (1, 1);
                     INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                         (1, 1, x'01', '1@x', 1, 1), (2, 1, x'02', '2@x', 1, 1);
                     INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES
                         (2, 4, 1, 1), (2, 5, 2, 0), (1, -3, 1, 0);
                     INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id,
                                         not_before, state, done_at, answered_at, uidvalidity, new_uid, new_uidvalidity) VALUES
                         (1, 1, 'move', 1, 1, 1, 0, 2, 0, 'done', unixepoch(), 5, 1, {found}, 1),
                         (2, 1, 'move', 1, 2, 2, 0, 2, 0, 'done', unixepoch(), 5, 1, {found} + 1, 1);
                     INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id,
                                         not_before, answered_at, new_uid, new_uidvalidity, original_uid) VALUES
                         (3, 1, 'move', 2, 0, 1, 0, 1, 0, 5, {found}, 1, 1);"
                ))
                .unwrap();
                drop(conn);
                let store = crate::Store::open(dir.path()).unwrap();
                let account = crate::AccountId(1);
                let settled = store.settle_undone_actions(account).unwrap();
                assert_eq!((settled.ready, settled.given_up), (0, 1), "{case}");
                assert!(!store.undo_action(crate::ActionId(2)).unwrap(), "{case}: too late");
                assert_eq!(store.reverse_action(crate::ActionId(2), 0).unwrap(), None, "{case}: too late");
                assert_eq!(store.due_actions(account, i64::MAX).unwrap(), [], "{case}");
                let copies = |mailbox| store.mailbox_copies(crate::MailboxId(mailbox)).unwrap();
                assert_eq!((copies(1).len(), copies(2).len()), (0, 2), "{case}");
                let told: Vec<u64> = store.take_lost_undos(account).unwrap().iter().map(|undo| undo.message).collect();
                assert_eq!(told, [1], "{case}: lost undos");
            }
        }
    }

    /// A store that has had migration 0094, also as one build ran it, with the
    /// columns of 0095 under another name, takes an undo that is refused after
    /// the upgrade and tells what was noted before it, each once.
    #[test]
    fn undos_from_before_the_upgrade_are_told_once() {
        let columns = ["lost_undo", "action"]
            .map(|table| format!("ALTER TABLE {table} ADD COLUMN settled_by TEXT NOT NULL DEFAULT '[]';"))
            .concat();
        for extra in ["", &columns] {
            let dir = tempfile::tempdir().unwrap();
            let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            migrate_to(&conn, version_before("TEMP TABLE arrived_snooze") + 1);
            conn.execute_batch(extra).unwrap();
            // The undo of moving 1 and 2 from the Inbox to Archive was given up, that
            // of moving 3 and 4 waits. 2 and 4 were moved on to Other since.
            conn.execute_batch(
                "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                 INSERT INTO mailbox (id, account_id, name, uidvalidity, read_at) VALUES
                     (1, 1, 'INBOX', 1, 10), (2, 1, 'Archive', 1, 10), (3, 1, 'Other', 1, 10);
                 INSERT INTO thread (id, account_id) VALUES (1, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', '1@x', 1, 1), (2, 1, x'02', '2@x', 1, 1), (3, 1, x'03', '3@x', 1, 1),
                     (4, 1, x'04', '4@x', 1, 1);
                 INSERT INTO mailbox_message (mailbox_id, uid, message_id) VALUES
                     (2, 1, 1), (3, 2, 2), (1, -30, 3), (3, 4, 4);
                 INSERT INTO lost_undo (account_id, action_id, message_id, subject, kind, source_mailbox_id,
                                        target_mailbox_id, target_name, read_after, unsure) VALUES
                     (1, 10, 1, '', 'move', 2, 1, 'INBOX', 0, 0), (1, 20, 2, '', 'move', 2, 1, 'INBOX', 0, 0);
                 INSERT INTO action (id, account_id, kind, mailbox_id, dest_mailbox_id, uid, message_id, prev_flags,
                                     not_before, uidvalidity, reverses, state, done_at) VALUES
                     (21, 1, 'move', 2, 3, 2, 2, 0, 0, 1, NULL, 'done', unixepoch()),
                     (30, 1, 'move', 2, 1, 3, 3, 0, 0, 1, 29, 'pending', NULL),
                     (40, 1, 'move', 2, 1, 4, 4, 0, 0, 1, 39, 'pending', NULL),
                     (41, 1, 'move', 2, 3, 4, 4, 0, 0, 1, NULL, 'done', unixepoch());",
            )
            .unwrap();
            drop(conn);
            let account = crate::AccountId(1);
            let store = crate::Store::open(dir.path()).unwrap();
            for undo in [30, 40] {
                store.reject_action(crate::ActionId(undo)).unwrap();
            }
            let sql = "SELECT count(*) FROM lost_undo WHERE newest_mailbox = 3";
            let noted: i64 = store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap();
            assert_eq!(noted, 4, "the folders there are");
            drop(store);
            let told = || {
                let store = crate::Store::open(dir.path()).unwrap();
                store.take_lost_undos(account).unwrap().iter().map(|undo| undo.message).collect::<Vec<_>>()
            };
            assert_eq!((told(), told()), (vec![1, 3], vec![]), "{extra}");
        }
    }

    /// What the user did after an undo, before the upgrade, counts for that undo,
    /// given up or still queued, if it settles where the message belongs.
    #[test]
    fn what_settled_an_undo_before_the_upgrade_is_written_down() {
        let version = version_before("ADD COLUMN settling_actions");
        // The later action: its kind, its mailbox and where it goes; the undo
        // is a move from Archive (2) to the Inbox (1), or takes the label 1 off.
        for (later, of_move, of_label) in [
            ("'move', 2, 3", true, false),
            ("'move', 1, 3", true, true),
            ("'move', 3, 1", true, true),
            ("'move', 3, 4", false, false),
            ("'add_label', 3, 1", true, true),
            ("'add_label', 3, 2", false, false),
            ("'remove_label', 1, NULL", true, true),
            ("'remove_label', 2, NULL", false, false),
            ("'delete', 2, NULL", true, false),
            ("'delete', 3, NULL", false, false),
            ("'set_flags', 1, NULL", false, false),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
            migrate_to(&conn, version);
            let mut rows = String::from(
                "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                 INSERT INTO mailbox (id, account_id, name, uidvalidity) VALUES
                     (1, 1, 'INBOX', 1), (2, 1, 'Archive', 1), (3, 1, 'Other', 1), (4, 1, 'More', 1);
                 INSERT INTO thread (id, account_id) VALUES (1, 1);",
            );
            // Messages with an undo of a move and of a label, each given up or
            // queued; then the same with the later action undone, and refused.
            let noted = ["'move', 2, 1", "'remove_label', NULL, 1"];
            let queued = ["'move', 2, 1", "'remove_label', 1, NULL"];
            for message in 1..=12 {
                let (undo, later_state) = ((message - 1) % 4, (message - 1) / 4);
                let (first, second) = (message * 10, message * 10 + 5);
                rows += &format!(
                    "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                         ({message}, 1, x'{message:02x}', '{message}@x', 1, 1);"
                );
                let kind = (undo % 2) as usize;
                rows += &if undo < 2 {
                    format!(
                        "INSERT INTO lost_undo (id, account_id, action_id, message_id, subject, kind, source_mailbox_id,
                                                target_mailbox_id, target_name, read_after, unsure) VALUES
                             ({message}, 1, {first}, {message}, '', {}, 'INBOX', 0, 0);",
                        noted[kind]
                    )
                } else {
                    format!(
                        "INSERT INTO action (id, account_id, message_id, kind, mailbox_id, dest_mailbox_id, uid,
                                             prev_flags, not_before, reverses) VALUES
                             ({first}, 1, {message}, {}, 1, 0, 0, 1);",
                        queued[kind]
                    )
                };
                // Done, done and undone, and still queued.
                let state = if later_state == 2 { "pending" } else { "done" };
                rows += &format!(
                    "INSERT INTO action (id, account_id, message_id, kind, mailbox_id, dest_mailbox_id, uid, prev_flags,
                                         not_before, state) VALUES
                         ({second}, 1, {message}, {later}, 2, 0, 0, '{state}');"
                );
                if later_state == 1 {
                    rows += &format!(
                        "INSERT INTO action (id, account_id, message_id, kind, mailbox_id, uid, prev_flags, not_before,
                                             state, reverses) VALUES
                             ({second} + 1, 1, {message}, 'set_flags', 1, 3, 0, 0, 'done', {second});"
                    );
                }
            }
            conn.execute_batch(&rows).unwrap();
            drop(conn);
            let store = crate::Store::open(dir.path()).unwrap();
            let found: Vec<(i64, String)> = store
                .read(|conn| {
                    let sql = "SELECT message_id, settling_actions FROM lost_undo
                               UNION ALL SELECT message_id, settling_actions FROM action WHERE settling_actions <> '[]'
                               ORDER BY 1";
                    let mut read = conn.prepare(sql)?;
                    let rows = read.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
                    Ok(rows.collect::<rusqlite::Result<_>>()?)
                })
                .unwrap();
            let expected: Vec<(i64, String)> = (1..=12)
                .filter_map(|message| {
                    let is_settled = message <= 4 && if message % 2 == 1 { of_move } else { of_label };
                    let is_queued = (message - 1) % 4 >= 2;
                    let list = if is_settled { format!("[{}]", message * 10 + 5) } else { "[]".to_string() };
                    (!is_queued || is_settled).then_some((message, list))
                })
                .collect();
            assert_eq!(found, expected, "{later}");
        }
    }

    /// Earlier versions queued an undo on a copy they had found, which may be
    /// another client's. Whether or not it was sent before, it is given up and
    /// told, and the copy is listed where it is. What the user queued, and an
    /// undo that needs no found copy, is sent as it is.
    #[test]
    fn an_undo_given_a_copy_before_the_upgrade_is_given_up() {
        let after = |change: &str| MIGRATIONS.iter().position(|script| script.contains(change)).unwrap() as u32 + 1;
        for version in ["ADD COLUMN reverses", "ADD COLUMN via_uid ", "DROP COLUMN made"].map(after) {
            for claimed in [0, 1] {
                let case = format!("version {version}, claimed: {claimed}");
                let dir = tempfile::tempdir().unwrap();
                let conn = Connection::open(dir.path().join("rimu.db")).unwrap();
                migrate_to(&conn, version);
                // Undos of a move (1) and of a label (2), and besides them the
                // user's own move (3), a flag change (4) and a label (5) back.
                conn.execute_batch(&format!(
                    "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
                     INSERT INTO mailbox (id, account_id, name, uidvalidity, read_at) VALUES
                         (1, 1, 'INBOX', 1, 10), (2, 1, 'Archive', 1, 10);
                     INSERT INTO thread (id, account_id) VALUES (1, 1);
                     INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size, date) VALUES
                         (1, 1, x'01', '1@x', 1, 1, 7), (2, 1, x'02', '2@x', 1, 1, 7), (3, 1, x'03', '3@x', 1, 1, 7),
                         (4, 1, x'04', '4@x', 1, 1, 7), (5, 1, x'05', '5@x', 1, 1, 7);
                     INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags, date) VALUES
                         (1, -11, 1, 1, 7), (1, -13, 3, 0, 7), (2, 6, 4, 0, 7), (1, 9, 5, 0, 7), (2, -15, 5, 0, 7);
                     INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id,
                                         not_before, uidvalidity, claimed, reverses, remove_flags) VALUES
                         (11, 1, 'move', 2, 3, 1, 1, 1, 0, 1, {claimed}, 1, 0),
                         (12, 1, 'remove_label', 2, 4, 2, 0, NULL, 0, 1, {claimed}, 2, 0),
                         (13, 1, 'move', 2, 5, 3, 0, 1, 0, 1, {claimed}, NULL, 0),
                         (14, 1, 'set_flags', 2, 6, 4, 1, NULL, 0, 1, {claimed}, 4, 1),
                         (15, 1, 'add_label', 1, 9, 5, 0, 2, 0, 1, {claimed}, 5, 0);"
                ))
                .unwrap();
                drop(conn);
                let store = crate::Store::open(dir.path()).unwrap();
                let account = crate::AccountId(1);
                let settled = store.settle_undone_actions(account).unwrap();
                assert_eq!((settled.ready, settled.given_up), (0, 2), "{case}");
                let left: Vec<_> =
                    store.due_actions(account, i64::MAX).unwrap().iter().map(|action| action.id.0).collect();
                assert_eq!(left, [13, 14, 15], "{case}");
                let told: Vec<u64> = store.take_lost_undos(account).unwrap().iter().map(|undo| undo.message).collect();
                assert_eq!(told, [1, 2], "{case}: lost undos");
                let copies = |mailbox| {
                    let mut all = store.mailbox_copies(crate::MailboxId(mailbox)).unwrap();
                    all.sort_by_key(|(uid, _)| *uid);
                    all.into_iter().map(|(uid, flags)| (uid, flags.0)).collect::<Vec<_>>()
                };
                assert_eq!((copies(1), copies(2)), (vec![(9, 0)], vec![(3, 1), (4, 0), (6, 0)]), "{case}");
                let listed = "SELECT count(*) FROM mailbox_message WHERE uid < 0 AND message_id = 1";
                assert_eq!(
                    store.read(|conn| Ok(conn.query_row(listed, [], |row| row.get::<_, i64>(0))?)).unwrap(),
                    0,
                    "{case}"
                );
            }
        }
    }
}
