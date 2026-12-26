//! Tests of bringing the ids of mail without a `Message-ID` into their
//! present form (`0093_synthetic_ids.sql`), and what waited for one of them is
//! tied to it (`0094_arrived_mail.sql`).

use rimu_model::ParsedMessage;
use rusqlite::Connection;

use crate::schema::{migrate_to, version_before};
use crate::*;

/// The header hash of the message most tests are about.
const HASH: &str = "0123456789abcdef0123456789abcdef";

/// The id an earlier version gave mail with a header hash. Input: the hash.
fn former(hash: &str) -> String {
    format!("former-{hash}@synthetic")
}

/// The id such mail has now. Input: the header hash.
fn current(hash: &str) -> String {
    format!("rimu-{hash}@synthetic")
}

/// A header hash of one repeated digit.
fn hash_of(digit: char) -> String {
    std::iter::repeat_n(digit, 32).collect()
}

/// Make a store of the version before the ids changed and open it with this
/// one.
///
/// Input: the directory and SQL with the rows it holds, after an account 1
/// with the mailboxes 1 (Inbox) and 2. Returns the open store.
fn upgraded(dir: &std::path::Path, rows: &str) -> Store {
    upgraded_from(dir, version_before("TEMP TABLE same_id"), rows)
}

/// [`upgraded`] from any version. Inputs: the directory, the version and the
/// rows.
fn upgraded_from(dir: &std::path::Path, version: u32, rows: &str) -> Store {
    let conn = Connection::open(dir.join("rimu.db")).unwrap();
    migrate_to(&conn, version);
    conn.execute_batch(
        "INSERT INTO account (id, email) VALUES (1, 'me@example.com');
         INSERT INTO mailbox (id, account_id, name, role, uidvalidity) VALUES (1, 1, 'INBOX', 'inbox', 1),
                                                                              (2, 1, 'Work', NULL, 1);",
    )
    .unwrap();
    conn.execute_batch(rows).unwrap();
    drop(conn);
    Store::open(dir).unwrap()
}

/// The texts a query finds, in its order.
fn texts(store: &Store, sql: &str) -> Vec<String> {
    store
        .read(|conn| {
            let mut stmt = conn.prepare(sql)?;
            let rows = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
            Ok(rows)
        })
        .unwrap()
}

/// Mail stored by an earlier version is the same mail when it is found in
/// another mailbox or downloaded again after the server renumbered, and a
/// reply to it joins its conversation.
#[test]
fn stored_mail_is_recognised_after_the_upgrade() {
    let raw = b"Subject: Report\r\n\r\nAll jobs ran.\r\n";
    let content = blobs::ContentHash::of(raw).0.iter().map(|byte| format!("{byte:02x}")).collect::<String>();
    let id = former(HASH);
    let dir = tempfile::tempdir().unwrap();
    let store = upgraded(
        dir.path(),
        &format!(
            "INSERT INTO thread (id, account_id) VALUES (4, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                 (9, 1, x'{content}', '{id}', 4, {});
             INSERT INTO thread_ref (account_id, ref, thread_id) VALUES (1, '{id}', 4);
             INSERT INTO mailbox_message (mailbox_id, uid, message_id) VALUES (1, 3, 9);",
            raw.len()
        ),
    );
    let parsed = ParsedMessage { message_id: current(HASH), subject: "Report".into(), ..Default::default() };
    let at = |mailbox, uid| Location { mailbox: MailboxId(mailbox), uid, flags: Flags::default(), modseq: None };
    assert_eq!(store.ingest(&at(2, 1), raw, &parsed).unwrap().doc_id, 9);
    let copies = store.copy_identities(MailboxId(1)).unwrap();
    assert_eq!(copies[0].message_id, current(HASH), "what the sync compares with the server");
    store.reset_mailbox(MailboxId(1)).unwrap();
    assert_eq!(store.ingest(&at(1, 103), raw, &parsed).unwrap().doc_id, 9);
    assert_eq!(texts(&store, "SELECT message_id FROM message"), [current(HASH)]);
    let reply =
        ParsedMessage { message_id: "reply@x".into(), references: vec![current(HASH)], ..Default::default() };
    let reply = store.ingest(&at(1, 104), b"Subject: Re: Report\r\n\r\nThanks\r\n", &reply).unwrap();
    assert_eq!(reply.thread, ThreadId(4));
}

/// A restored snooze and draft waited for a message under its old id, and the
/// message was stored meanwhile, so none comes that would tie them. The upgrade
/// does it, in the same account only, and leaves what the user set since. It
/// does so too where an earlier upgrade has brought the ids up to date.
#[test]
fn what_waited_for_a_stored_message_is_tied_to_it() {
    check_what_waited("TEMP TABLE same_id", former);
    check_what_waited("TEMP TABLE arrived_snooze", current);
}

/// Upgrade a store in which things wait for messages that are stored.
///
/// Inputs: a text of the first change of the schema it is to get, and the form
/// of the ids it has.
fn check_what_waited(change: &str, former: fn(&str) -> String) {
    let hash = |digit| hash_of(digit);
    let dir = tempfile::tempdir().unwrap();
    let store = upgraded_from(
        dir.path(),
        version_before(change),
        &format!(
            "INSERT INTO account (id, email) VALUES (2, 'other@example.com');
             INSERT INTO thread (id, account_id) VALUES (1, 1), (2, 1), (3, 1), (4, 2), (5, 1), (6, 1);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                 (1, 1, x'01', '{}', 1, 1), (2, 1, x'02', '{}', 2, 1), (3, 1, x'03', '{}', 3, 1),
                 (4, 2, x'04', '{}', 4, 1), (5, 1, x'05', '{}', 5, 1), (6, 1, x'06', '{}', 6, 1);
             INSERT INTO snooze (thread_id, until, key) VALUES (3, 99, 'newer');
             INSERT INTO waiting_snooze (id, account_id, until, returned_at, key) VALUES
                 (1, 1, 11, NULL, 'one'), (2, 1, 12, 7, 'two'), (3, 1, 13, NULL, 'three'), (4, 1, 14, NULL, 'four'),
                 (5, 1, 15, NULL, 'five');
             INSERT INTO waiting_snooze_message (message_id, snooze_id) VALUES
                 ('{}', 1), ('{}', 2), ('{}', 3), ('{}', 4), ('{}', 5), ('{}', 5), ('{}', 5);
             INSERT INTO draft (id, account_id, updated_at, in_reply_to) VALUES
                 (1, 1, 0, NULL), (2, 1, 0, NULL), (3, 1, 0, NULL), (4, 1, 0, 2);
             INSERT INTO waiting_draft_link (draft_id, kind, message_id) VALUES
                 (1, 'reply', '{}'), (2, 'forward', '{}'), (3, 'reply', '{}'), (4, 'reply', '{}');",
            // Stored under the old id and, downloaded by a later version, the present one.
            former(&hash('1')),
            current(&hash('2')),
            former(&hash('3')),
            former(&hash('4')),
            former(&hash('5')),
            current(&hash('6')),
            // The snoozes.
            former(&hash('1')),
            former(&hash('2')),
            former(&hash('3')),
            former(&hash('4')),
            former(&hash('5')),
            former(&hash('6')),
            former(&hash('7')),
            // The drafts.
            former(&hash('1')),
            former(&hash('2')),
            former(&hash('4')),
            former(&hash('1')),
        ),
    );
    let snoozed = "SELECT thread_id || ' ' || until || ' ' || coalesce(returned_at, '-') || ' ' || key FROM snooze
                   ORDER BY thread_id";
    assert_eq!(texts(&store, snoozed), ["1 11 - one", "2 12 7 two", "3 99 - newer", "6 15 - five"]);
    assert_eq!(texts(&store, "SELECT key FROM waiting_snooze"), ["four"], "another account has that message");
    assert_eq!(texts(&store, "SELECT message_id FROM waiting_snooze_message"), [current(&hash('4'))]);
    let links = "SELECT id || ' ' || coalesce(in_reply_to, '-') || ' ' || coalesce(forward_of, '-') FROM draft ORDER BY id";
    assert_eq!(texts(&store, links), ["1 1 -", "2 - 2", "3 - -", "4 2 -"]);
}

/// A conversation that was moved since a restore is no longer snoozed, so what
/// waited for it goes. That one was only unsnoozed is written down nowhere.
#[test]
fn what_waited_to_snooze_a_conversation_moved_since_goes() {
    for (change, form) in [("TEMP TABLE same_id", former as fn(&str) -> String), ("TEMP TABLE arrived_snooze", current)]
    {
        let ids = [form(&hash_of('1')), form(&hash_of('2'))];
        let dir = tempfile::tempdir().unwrap();
        let store = upgraded_from(
            dir.path(),
            version_before(change),
            &format!(
                "INSERT INTO thread (id, account_id) VALUES (1, 1), (2, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', '{0}', 1, 1), (2, 1, x'02', '{1}', 2, 1), (3, 1, x'03', 'reply@x', 1, 1);
                 INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id,
                                     not_before, state) VALUES
                     (1, 'move', 1, 5, 3, 0, 2, 0, 'done'), (1, 'flags', 1, 6, 2, 0, NULL, 0, 'done');
                 INSERT INTO waiting_snooze (id, account_id, until, key) VALUES (1, 1, 11, 'one'), (2, 1, 12, 'two');
                 INSERT INTO waiting_snooze_message (message_id, snooze_id) VALUES ('{0}', 1), ('{1}', 2);",
                ids[0], ids[1]
            ),
        );
        assert_eq!(texts(&store, "SELECT key FROM snooze"), ["two"], "{change}");
        assert_eq!(texts(&store, "SELECT key FROM waiting_snooze"), Vec::<String>::new(), "{change}");
    }
}

/// A restored draft was made a forward before the upgrade, or a reply: it does
/// not get back the link it had. One that waits for both gets both.
#[test]
fn a_draft_that_was_made_another_kind_keeps_it() {
    for (change, form) in [("TEMP TABLE same_id", former as fn(&str) -> String), ("TEMP TABLE arrived_snooze", current)]
    {
        let id = form(&hash_of('1'));
        let dir = tempfile::tempdir().unwrap();
        let store = upgraded_from(
            dir.path(),
            version_before(change),
            &format!(
                "INSERT INTO thread (id, account_id) VALUES (1, 1);
                 INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                     (1, 1, x'01', '{id}', 1, 1), (2, 1, x'02', 'two@x', 1, 1);
                 INSERT INTO draft (id, account_id, updated_at, in_reply_to, forward_of) VALUES
                     (1, 1, 0, NULL, 2), (2, 1, 0, 2, NULL), (3, 1, 0, NULL, 2);
                 INSERT INTO waiting_draft_link (draft_id, kind, message_id) VALUES
                     (1, 'reply', '{id}'), (2, 'forward', '{id}'), (3, 'reply', '{id}'), (3, 'forward', 'two@x');"
            ),
        );
        let links =
            "SELECT id || ' ' || coalesce(in_reply_to, '-') || ' ' || coalesce(forward_of, '-') FROM draft ORDER BY id";
        assert_eq!(texts(&store, links), ["1 - 2", "2 2 -", "3 1 2"], "{change}");
        let waiting = "SELECT draft_id || ' ' || kind FROM waiting_draft_link ORDER BY draft_id, kind";
        assert_eq!(texts(&store, waiting), ["3 forward", "3 reply"], "{change}");
    }
}

/// Every place that names a message by its id gets the present form, and no
/// other id is touched.
#[test]
fn every_stored_id_is_brought_up_to_date() {
    let id = former(HASH);
    let others = [
        format!("Former-{HASH}@synthetic"),
        format!("two-words-{HASH}@synthetic"),
        format!("-{HASH}@synthetic"),
        format!("former-{}@synthetic", HASH.to_uppercase()),
        format!("former-{}@synthetic", &HASH[1..]),
        format!("former-{HASH}0@synthetic"),
        format!("former-{HASH}@synthetic.example"),
        format!("former-{HASH}@example.com"),
        "rimu-draft-0123456789abcdef01234567@example.com".to_string(),
    ];
    let other_rows: Vec<String> = others.iter().map(|id| format!("(1, '{id}', 1)")).collect();
    let dir = tempfile::tempdir().unwrap();
    let store = upgraded(
        dir.path(),
        &format!(
            "INSERT INTO thread (id, account_id) VALUES (1, 1);
             INSERT INTO thread_ref (account_id, ref, thread_id) VALUES {};
             INSERT INTO draft (id, account_id, updated_at, message_id, cancelled_anchor, dirty) VALUES
                 (1, 1, 0, '{id}', '{id}', 0);
             INSERT INTO draft_copy (account_id, message_id, content_hash) VALUES (1, '{id}', x'01');
             INSERT INTO draft_tombstone (account_id, message_id) VALUES (1, 'former-{}@synthetic');
             INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, not_before, thread_anchor) VALUES
                 (1, x'02', 'me@example.com', 'a@example.com', 0, '{id}');
             INSERT INTO waiting_snooze (id, account_id, until) VALUES (1, 1, 5);
             INSERT INTO waiting_snooze_message (message_id, snooze_id) VALUES ('{id}', 1), ('{}', 1);
             INSERT INTO waiting_draft_link (draft_id, kind, message_id) VALUES (1, 'reply', '{id}');
             INSERT INTO kept_file (content_hash, message_id, size, added_at) VALUES (x'03', '{id}', 1, 0);",
            other_rows.join(", "),
            hash_of('7'),
            current(HASH),
        ),
    );
    let mut kept = others.to_vec();
    kept.sort();
    assert_eq!(texts(&store, "SELECT ref FROM thread_ref ORDER BY ref"), kept);
    for (table, column) in [
        ("draft", "message_id"),
        ("draft", "cancelled_anchor"),
        ("draft_copy", "message_id"),
        ("outbox", "thread_anchor"),
        ("waiting_snooze_message", "message_id"),
        ("waiting_draft_link", "message_id"),
        ("kept_file", "message_id"),
    ] {
        assert_eq!(texts(&store, &format!("SELECT {column} FROM {table}")), [current(HASH)], "{table}.{column}");
    }
    assert_eq!(texts(&store, "SELECT message_id FROM draft_tombstone"), [current(&hash_of('7'))]);
    assert_eq!(texts(&store, "SELECT CAST(dirty AS TEXT) FROM draft"), ["0"], "nothing to upload again");
}

/// Conversations that were split because one message had two ids are one
/// again, also through a third, and a snooze goes along. Those of another
/// account stay apart.
#[test]
fn split_conversations_are_joined() {
    let (a, b) = (hash_of('a'), hash_of('b'));
    let dir = tempfile::tempdir().unwrap();
    let store = upgraded(
        dir.path(),
        &format!(
            "INSERT INTO account (id, email) VALUES (2, 'other@example.com');
             INSERT INTO thread (id, account_id) VALUES (1, 1), (2, 1), (3, 1), (4, 1), (5, 2);
             INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size) VALUES
                 (1, 1, x'01', '{fa}', 1, 1), (2, 1, x'02', '{fb}', 2, 1), (3, 1, x'03', '3@x', 3, 1),
                 (4, 1, x'04', '4@x', 4, 1), (5, 2, x'05', '{ca}', 5, 1);
             INSERT INTO thread_ref (account_id, ref, thread_id) VALUES
                 (1, '{fa}', 1), (1, '{ca}', 3), (1, '3@x', 3), (1, '{cb}', 3), (1, '{fb}', 2), (1, '4@x', 4),
                 (2, '{ca}', 5);
             INSERT INTO snooze (thread_id, until) VALUES (3, 50), (2, 60);",
            fa = former(&a),
            ca = current(&a),
            fb = former(&b),
            cb = current(&b),
        ),
    );
    let threads = texts(&store, "SELECT id || ':' || thread_id FROM message ORDER BY id");
    assert_eq!(threads, ["1:1", "2:1", "3:1", "4:4", "5:5"]);
    assert_eq!(
        texts(&store, "SELECT account_id || ':' || ref || ':' || thread_id FROM thread_ref ORDER BY account_id, ref"),
        [
            "1:3@x:1".to_string(),
            "1:4@x:4".to_string(),
            format!("1:{}:1", current(&a)),
            format!("1:{}:1", current(&b)),
            format!("2:{}:5", current(&a)),
        ]
    );
    assert_eq!(texts(&store, "SELECT CAST(id AS TEXT) FROM thread ORDER BY id"), ["1", "4", "5"]);
    assert_eq!(texts(&store, "SELECT CAST(thread_id AS TEXT) FROM snooze"), ["1"]);
}

/// Two drafts never come to share an id: they would replace each other on
/// the server. The one with the former id becomes a draft of its own, with
/// the copies it has there, and a pending removal does not take the other.
#[test]
fn two_drafts_of_one_message_stay_two() {
    let dir = tempfile::tempdir().unwrap();
    let store = upgraded(
        dir.path(),
        &format!(
            "INSERT INTO draft (id, account_id, markdown, updated_at, message_id, dirty) VALUES
                 (1, 1, 'one', 0, '{former}', 0), (2, 1, 'two', 0, '{current}', 0);
             INSERT INTO draft_copy (account_id, message_id, content_hash) VALUES
                 (1, '{former}', x'01'), (1, '{current}', x'02');
             INSERT INTO draft_tombstone (account_id, message_id) VALUES (1, 'earlier-{HASH}@synthetic');",
            former = former(HASH),
            current = current(HASH),
        ),
    );
    let ids = texts(&store, "SELECT message_id FROM draft ORDER BY id");
    assert!(ids[0].starts_with("rimu-draft-") && ids[0].ends_with("@example.com"), "{ids:?}");
    assert_eq!(ids[1], current(HASH));
    assert_eq!(texts(&store, "SELECT message_id FROM draft_copy ORDER BY content_hash"), ids);
    let uploads = store.drafts_to_upload(AccountId(1)).unwrap();
    assert_eq!(uploads.iter().map(|upload| upload.id).collect::<Vec<_>>(), [DraftId(1)]);
    assert!(texts(&store, "SELECT message_id FROM draft_tombstone").is_empty());
}
