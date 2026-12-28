//! Checks that the statements run for every message, or for the first list
//! the app shows, find their rows through an index.
//!
//! A statement that reads a whole table is not wrong, only slow, and only
//! with a lot of mail, so no other test notices. These read SQLite's own
//! description of how it would run each statement (`EXPLAIN QUERY PLAN`).

use rusqlite::{Connection, ToSql};

use crate::conversations::{marks_sql, size_sql, window_sql, ConversationFilter, Listing, Scope};
use crate::db::Store;
use crate::outbox::BLOB_IN_USE;
use crate::outgoing_threads::{FILED_BY_HEADER_ID, SENT_UNDER};
use crate::query::{count_where_sql, in_mailboxes_with, list_where_sql, MARKED_DOCS};
use crate::scans::{waiting_sql, CONVERSATIONS_WITH_PICTURE};
use crate::snooze::inbox_copy_in;
use crate::types::MailboxRole;

/// An empty store with the current schema.
///
/// Returns the store and the directory it lives in.
fn store() -> (tempfile::TempDir, Store) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    (dir, store)
}

/// How SQLite would run a statement.
///
/// Inputs: a connection, the statement and its parameters. Returns the
/// steps of the plan, one line each.
fn plan(conn: &Connection, sql: &str, params: &[&dyn ToSql]) -> Vec<String> {
    let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).unwrap();
    stmt.query_map(params, |row| row.get(3)).unwrap().collect::<rusqlite::Result<Vec<String>>>().unwrap()
}

/// Whether a step of a plan reads a whole table (or a whole index of it).
///
/// Inputs: the plan and the table's name or alias in the statement.
fn scans(plan: &[String], table: &str) -> bool {
    plan.iter().any(|step| step == &format!("SCAN {table}") || step.starts_with(&format!("SCAN {table} ")))
}

/// The lookups of a message by its Message-ID use the index on it: the one
/// made for every downloaded message, and the ones for the message a draft
/// answers or forwards (as written in `drafts.rs`).
#[test]
fn a_message_id_is_looked_up_through_its_index() {
    const ANSWERED: &str = "SELECT id FROM message WHERE account_id = ?1 AND message_id = ?2 ORDER BY id LIMIT 1";
    let (_dir, store) = store();
    let uses_index =
        |plan: &[String]| plan.iter().any(|step| step.contains("message_by_header_id (account_id=? AND message_id=?)"));
    store
        .read(|conn| {
            let filed = plan(conn, FILED_BY_HEADER_ID, &[&1i64, &"a@x", &-1i64]);
            assert!(uses_index(&filed) && !scans(&filed, "m"), "{filed:#?}");
            let answered = plan(conn, ANSWERED, &[&1i64, &"a@x"]);
            assert!(uses_index(&answered) && !scans(&answered, "message"), "{answered:#?}");
            // For every sent message, by the id it was sent with too.
            let copies = format!("SELECT c.id FROM message c WHERE c.id IN ({SENT_UNDER}) AND c.counted IN (2, 3)");
            let copies = plan(conn, &copies, &[&1i64, &"a@x"]);
            assert!(uses_index(&copies) && !scans(&copies, "c") && !scans(&copies, "message"), "{copies:#?}");
            assert!(
                copies.iter().any(|step| step.contains("message_sent_as (account_id=? AND sent_as=?)")),
                "{copies:#?}"
            );
            Ok(())
        })
        .unwrap();
}

/// Checking whether a file is still used, which happens for every deleted
/// message, does not read the whole message table.
#[test]
fn a_files_use_is_checked_without_reading_every_message() {
    let (_dir, store) = store();
    store
        .read(|conn| {
            let steps = plan(conn, BLOB_IN_USE, &[&&[0u8; 32][..]]);
            assert!(steps.iter().any(|step| step.contains("(account_id=? AND content_hash=?)")), "{steps:#?}");
            assert!(!scans(&steps, "message") && !scans(&steps, "m"), "{steps:#?}");
            Ok(())
        })
        .unwrap();
}

/// The marks kept with messages are found without reading every message.
#[test]
fn marked_messages_are_found_through_their_index() {
    let (_dir, store) = store();
    store
        .read(|conn| {
            let steps = plan(conn, MARKED_DOCS, &[&4i64]);
            let marks: Vec<&String> = steps.iter().filter(|step| step.contains(" message ")).collect();
            assert!(!marks.is_empty() && marks.iter().all(|s| s.contains("message_sent_marks")), "{steps:#?}");
            Ok(())
        })
        .unwrap();
}

/// The next attachment that waits for text recognition is the first entry of
/// the queue's index, found without sorting the queue, and pictures are
/// compared through the index on their size.
#[test]
fn waiting_scans_come_from_the_queues_index_in_order() {
    let (_dir, store) = store();
    store
        .read(|conn| {
            let next = plan(conn, &waiting_sql(), &[&true]);
            assert!(next[0].contains("scan_waiting"), "{next:#?}");
            assert!(!next.iter().any(|step| step.contains("TEMP B-TREE")), "{next:#?}");
            assert!(!scans(&next, "a") && !scans(&next, "m") && !scans(&next, "mm"), "{next:#?}");
            let repeated = plan(conn, CONVERSATIONS_WITH_PICTURE, &[&1i64, &"image/png", &4i64]);
            assert!(repeated.iter().any(|step| step.contains("attachment_inline_by_size (size=? AND mime=?)")));
            let deleted = plan(conn, "SELECT 1 FROM scan WHERE text_id = ?1", &[&1i64]);
            assert!(deleted[0].contains("scan_by_text"), "{deleted:#?}");
            Ok(())
        })
        .unwrap();
}

/// "All inboxes", the other lists of a role, Snoozed and the conversations
/// back from a snooze look their copies up by mailbox id instead of reading
/// every copy in the store, and the size of a listed conversation is counted
/// from its own messages.
#[test]
fn lists_of_a_role_read_only_the_mailboxes_with_it() {
    let (_dir, store) = store();
    let archive = [MailboxRole::Archive, MailboxRole::All];
    let listings = [
        ("All inboxes", Scope::Roles(&[MailboxRole::Inbox]).listing()),
        ("Archive", Scope::Roles(&archive).listing()),
        ("Snoozed", Scope::Snoozed.listing()),
        ("returned", Listing::returned(inbox_copy_in(&[1, 2]))),
    ];
    let filters =
        [ConversationFilter::default(), ConversationFilter { unread: true, starred: true, attachments: true }];
    store
        .read(|conn| {
            let by_mailbox = |name: &str, steps: &[String]| {
                assert!(
                    steps.iter().any(|s| s.starts_with("SEARCH mm") && s.contains("(mailbox_id=?")),
                    "{name} {steps:#?}"
                );
                assert!(!scans(steps, "mm") && !scans(steps, "m"), "{name} {steps:#?}");
            };
            for (name, listing) in &listings {
                for filter in filters {
                    by_mailbox(name, &plan(conn, &window_sql(listing, filter, &[]), &[&100i64, &0i64]));
                }
                let size = plan(conn, &size_sql(listing), &[&1i64]);
                assert!(!scans(&size, "t") && !scans(&size, "mm"), "{name} {size:#?}");
                assert!(!size.iter().any(|s| s.contains("(mailbox_id=?")), "found by message: {name} {size:#?}");
                let marks = plan(conn, &marks_sql(listing), &[&1i64]);
                assert!(!scans(&marks, "m") && !scans(&marks, "mm") && !scans(&marks, "fc"), "{name} {marks:#?}");
                assert!(!marks.iter().any(|s| s.contains("(mailbox_id=?")), "found by message: {name} {marks:#?}");
            }
            let condition = in_mailboxes_with(&archive);
            by_mailbox("messages", &plan(conn, &list_where_sql(&condition), &[&100i64, &0i64]));
            by_mailbox("counts", &plan(conn, &count_where_sql(&condition), &[]));
            Ok(())
        })
        .unwrap();
}
