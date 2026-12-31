//! Tests of the reader: that it knows every table and column there is, and
//! that it reads older schemas.

use std::collections::BTreeMap;

use super::super::fixture::{full_store, NOW};
use super::*;
use crate::db::Store;

/// Tables with nothing to back up, and why. "Mail" is made again by sync,
/// "derived" from other tables, "fetched" is on the internet.
const LEFT_OUT: [(&str, &str); 38] = [
    ("account_id_floor", "in the header's ids"),
    ("action", "queued changes of mail are not repeated after a restore"),
    ("action_batch", "as `action`"),
    ("address", "derived from mail"),
    ("attachment", "mail"),
    ("copied_move", "as `action`"),
    ("draft_dropped", "for windows open right now"),
    ("draft_sent_copy", "as `cancelled_sign` of `draft`: a backup has the picture as attached"),
    ("draft_tombstone", "a queued deletion on the server, as `action`"),
    ("garbled_text", "a repair of old rows"),
    ("invite_version", "derived from mail"),
    ("kept_file", "mail, until the next sync"),
    ("lost_undo", "as `action`"),
    ("mailbox_count", "derived"),
    ("mailbox_id_floor", "in the header's ids"),
    ("mailbox_message", "mail"),
    ("message", "mail"),
    ("message_person", "derived from mail"),
    ("sent_envelope", "names people for the address book only"),
    ("message_id_floor", "in the header's ids"),
    ("reading_clock", "as `action`"),
    ("recognized_text", "read from the attachments again"),
    ("scan", "derived from mail"),
    ("sender_logo", "fetched"),
    ("smart_count", "derived"),
    ("smart_member", "derived"),
    ("smart_rule", "part of the schema"),
    ("smime_certificate", "learned from mail"),
    ("template_removed", "for undo; a recovery reads it from the damaged database"),
    ("sqlite_sequence", "SQLite's own"),
    ("sqlite_stat1", "SQLite's own"),
    ("sqlite_stat4", "SQLite's own"),
    ("stale_index", "about the search indexes, which are built anew"),
    ("system_search", "derived"),
    ("system_search_removed", "derived"),
    ("thread", "derived from mail; a snooze names its messages instead"),
    ("thread_ref", "derived from mail"),
    ("tracker_list", "fetched"),
];

/// Columns of the tables that are read which are left out, and why.
const LEFT_OUT_COLUMNS: [(&str, &[&str]); 8] = [
    // Where the server is with the mailbox: starts anew, as its mail does.
    ("mailbox", &["uidvalidity", "uidnext", "highestmodseq", "read_at", "was_drafts"]),
    // The revision belongs to open windows; the others say how a message
    // whose sending was cancelled had been built, and the user chooses anew.
    // Without `copies_unrecorded` nothing on the server is taken for a
    // restored draft's own that is not known to be.
    ("draft", &["revision", "cancelled_sign", "cancelled_footer", "cancelled_anchor", "copies_unrecorded"]),
    // Where the copy is on the server: found again by its hash.
    ("draft_copy", &["mailbox_id", "uidvalidity", "uid"]),
    // A restored message is held, whatever it waited for. The original is
    // named by its row id, which is another one after a restore.
    ("outbox", &["not_before", "last_attempt", "scheduled", "original_id", "original_mark"]),
    // Follows from the name, and from the file.
    ("template", &["name_key"]),
    ("template_file", &["size"]),
    // The first of `pgp_key_address`.
    ("pgp_key", &["email", "source"]),
    // Only keys from files are backed up, and such a key wins over the others.
    ("pgp_key_address", &["first_seen", "announced_at", "encrypted_at"]),
];

/// Every table and column is either read or left out on purpose. Whoever
/// adds one decides which, here and in `docs/architecture.md`.
#[test]
fn every_table_and_column_is_backed_up_or_left_out_on_purpose() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let schema: BTreeMap<String, Vec<String>> = store
        .read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT t.name, c.name FROM sqlite_master t, pragma_table_info(t.name) c WHERE t.type = 'table'",
            )?;
            let mut rows = stmt.query([])?;
            let mut schema: BTreeMap<String, Vec<String>> = BTreeMap::new();
            while let Some(row) = rows.next()? {
                schema.entry(row.get(0)?).or_default().push(row.get(1)?);
            }
            Ok(schema)
        })
        .unwrap();
    for (name, columns) in &schema {
        let read = LOCAL_TABLES.iter().find(|table| table.name == name);
        let left_out = LEFT_OUT.iter().any(|(table, _)| table == name);
        let Some(table) = read else {
            assert!(left_out, "table {name}: back it up or say in LEFT_OUT why not");
            continue;
        };
        assert!(!left_out, "table {name} is in both lists");
        let skipped = LEFT_OUT_COLUMNS.iter().find(|(table, _)| table == name).map_or(&[][..], |(_, columns)| columns);
        for column in columns {
            let (read, skipped) = (table.columns.contains(&column.as_str()), skipped.contains(&column.as_str()));
            assert!(read != skipped, "column {name}.{column}: back it up or say in LEFT_OUT_COLUMNS why not");
        }
    }
    for table in &LOCAL_TABLES {
        let columns = schema.get(table.name).unwrap_or_else(|| panic!("no table {}", table.name));
        for column in table.columns.iter().chain(table.key) {
            assert!(columns.iter().any(|found| found == column), "no column {}.{column}", table.name);
        }
    }
}

#[test]
fn everything_local_is_read() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(dir.path());
    let snapshot = store.read(|conn| Ok(Snapshot::read(conn, &store.template_files))).unwrap();
    assert!(snapshot.incomplete.is_empty(), "{:?}", snapshot.incomplete);
    let me = &snapshot.data.accounts[0];
    assert_eq!((me.email.as_str(), me.label.as_str()), ("me@example.com", "Private"));
    assert_eq!(me.signature, "Best,\nMe");
    assert_eq!(me.imap, Some(ServerData { host: "imap.example.com".into(), port: 993 }));
    assert_eq!(me.imap_security.as_deref(), Some("starttls"));
    assert_eq!(me.default_from.as_deref(), Some("alias@example.com"));
    assert_eq!(me.snoozes[0].messages, ["one@x.example"]);
    assert_eq!(me.rules[0].actions[0].mailbox.as_ref().unwrap().name, "Work/Bills");
    assert_eq!(me.drafts[0].reply_to.as_deref(), Some("two@x.example"));
    assert_eq!(me.outbox[0].thread_anchor.as_deref(), Some("two@x.example"));
    assert_eq!((me.outbox[0].files[0].filename.as_str(), me.outbox[0].files[0].place), ("photo.heic", 0));
    assert_eq!(me.invite_answers[0].answered_at, NOW - 6);
    assert_eq!(snapshot.data.accounts[1].username.as_deref(), Some("worker"));
    assert_eq!(snapshot.data.pgp_keys[0].emails, ["friend@example.org"]);
    // Every file the data names can be had.
    let hashes = snapshot.data.file_hashes();
    assert_eq!(hashes.len(), 5);
    for hash in hashes {
        let bytes = snapshot.file(hash, &store.blobs, &store.template_files).unwrap();
        assert_eq!(blake3::hash(&bytes).to_hex().as_str(), hash);
    }
}

/// A key a sender announced in mail comes again with the mail; only keys the
/// user added are read.
#[test]
fn keys_learned_from_mail_are_left_out() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    for (number, source) in [crate::PgpKeySource::Autocrypt, crate::PgpKeySource::File].into_iter().enumerate() {
        let fingerprint = format!("{number:040}");
        let key = crate::NewPgpKey {
            fingerprint: &fingerprint,
            key_ids: &[],
            email: "a@example.com",
            key: b"k",
            source,
            announced_at: 5,
        };
        store.save_pgp_key(&key, NOW, &|_| None).unwrap();
    }
    let snapshot = store.read(|conn| Ok(Snapshot::read(conn, &store.template_files))).unwrap();
    assert_eq!(snapshot.data.pgp_keys.len(), 1);
}

/// The backup before a migration reads whatever schema it finds: tables and
/// columns that came later are empty.
#[test]
fn every_older_schema_can_be_read() {
    for version in 1..crate::schema::supported_version() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::migrate_to(&conn, version);
        conn.execute_batch("INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me')").unwrap();
        let snapshot = Snapshot::read(&conn, Path::new("/nonexistent"));
        assert!(snapshot.incomplete.is_empty(), "version {version}: {:?}", snapshot.incomplete);
        assert_eq!(snapshot.data.accounts[0].email, "me@example.com");
        assert!(snapshot.data.accounts[0].signature_on_new);
    }
}

/// Rows are missing between the last one that was read from the start of a table
/// and the first one read from its end. Those two were read, whoever they
/// belong to.
#[test]
fn only_a_row_between_those_that_were_read_may_be_missing() {
    let missing = Missing { any: true, from: Some(vec![2, 5]), to: Some(vec![4, 0]) };
    let may_be = [[2, 6], [3, 0], [3, 900]];
    let was_read = [[1, 9], [2, 0], [2, 5], [4, 0], [4, 1], [5, 0]];
    assert!(may_be.iter().all(|key| missing.may_have(key)));
    assert!(!was_read.iter().any(|key| missing.may_have(key)));
    let open = Missing { any: true, from: None, to: None };
    assert!(open.may_have(&[0, 0]));
    assert!(!Missing { any: false, ..open }.may_have(&[0, 0]));
}
