//! Tests of rows that a recovery can read and that have a value of the wrong
//! kind: what the user wrote is there after it or is told as lost.

use super::fixture::{full_store, NOW};
use super::omissions::LostParts;
use super::recovery::tests::spoil_tables;
use super::recovery::{recover_keeping_unsent, RecoveryPlaces};
use super::recovery_unplaced_tests::{left, start, unsent, waiting};
use super::summary::Counts;
use crate::Store;

/// Texts with the names of their files.
type Texts = Vec<(String, Vec<String>)>;

/// What of a store is only on this Mac.
#[derive(Debug, Clone, PartialEq)]
struct Seen {
    /// The drafts in an account.
    drafts: Texts,
    /// Those without one, with the bytes of their files.
    left: Texts,
    /// The subjects in the outboxes.
    waiting: Vec<String>,
    /// Whether each rule runs.
    rules: Vec<bool>,
    /// How many conversations are snoozed.
    snoozes: i64,
    /// The names of the templates, with their files.
    templates: Texts,
    /// What the recovery says is lost.
    lost: LostParts,
    /// What it says it did not put back.
    without: Counts,
    /// How many things it says it could not use.
    unusable: usize,
}

/// One text with its files.
fn text(text: &str, files: &[&str]) -> (String, Vec<String>) {
    (text.to_string(), files.iter().map(|file| file.to_string()).collect())
}

/// What there is of [`full_store`] when nothing is lost.
fn all() -> Seen {
    Seen {
        drafts: vec![text("An unsent answer", &["plan.txt"])],
        left: vec![text("Written before it went", &["left behind"])],
        waiting: vec!["On its way".into()],
        rules: vec![true],
        snoozes: 1,
        templates: vec![text("Offer", &["price.pdf"])],
        lost: LostParts::default(),
        without: Counts::default(),
        unusable: 0,
    }
}

/// Write a value into the database as damage does: no trigger runs and no
/// constraint is checked. Inputs: the places and a statement that changes one row.
pub(super) fn garble(places: &RecoveryPlaces, sql: &str) {
    let mut conn = rusqlite::Connection::open(places.store.join("rimu.db")).unwrap();
    conn.pragma_update(None, "foreign_keys", false).unwrap();
    let tx = conn.transaction().unwrap();
    let triggers: Vec<(String, String)> = {
        let mut stmt = tx.prepare("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'").unwrap();
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?))).unwrap();
        rows.collect::<rusqlite::Result<_>>().unwrap()
    };
    triggers.iter().for_each(|(name, _)| tx.execute_batch(&format!("DROP TRIGGER \"{name}\"")).unwrap());
    assert_eq!(tx.execute(sql, []).unwrap(), 1, "{sql}");
    triggers.iter().for_each(|(_, sql)| tx.execute_batch(sql).unwrap());
    tx.commit().unwrap();
}

/// Garble one value of [`full_store`], damage a table of mail and recover.
///
/// Inputs: the statement and whether there is a backup from before. Returns what
/// is there then.
fn recovered(sql: &str, has_backup: bool) -> Seen {
    let (_dir, places, store) = start();
    if has_backup {
        store.back_up_now(&places.backups, NOW - 40).unwrap();
    }
    // A store with some of these does not open, so they come last.
    spoil_tables(store, &places.store, &["mailbox_message"]);
    garble(&places, sql);
    let report = recover_keeping_unsent(&places, NOW, &mut |message| {
        assert!(message.item.state != crate::OutboxState::Sent);
        message.raw.is_some().then(|| unsent(message))
    })
    .unwrap();
    let store = Store::open(&places.store).unwrap();
    let drafts = store.drafts().unwrap().into_iter().map(|draft| {
        let content = store.draft(draft.id).unwrap();
        (content.markdown, content.attachments.into_iter().map(|file| file.filename).collect())
    });
    let templates = store.templates().unwrap().into_iter();
    let count = "SELECT (SELECT count(*) FROM snooze) + (SELECT count(*) FROM waiting_snooze)";
    Seen {
        drafts: drafts.collect(),
        left: left(&store),
        waiting: waiting(&store),
        rules: store.rules(None).unwrap().into_iter().map(|rule| rule.enabled).collect(),
        snoozes: store.read(|conn| Ok(conn.query_row(count, [], |row| row.get(0))?)).unwrap(),
        templates: templates.map(|one| (one.name, one.files.into_iter().map(|file| file.filename).collect())).collect(),
        lost: LostParts::of(&report.lost),
        without: report.without_account,
        unusable: report.salvaged.unusable,
    }
}

/// A case: a statement, and what is different then from [`all`].
type Case = (&'static str, fn(&mut Seen));

/// Compare what is there after each case, all at once.
fn check(cases: &[Case], has_backup: bool) {
    let mut wrong = Vec::new();
    for (sql, change) in cases {
        let mut expected = all();
        change(&mut expected);
        let found = recovered(sql, has_backup);
        if found != expected {
            wrong.push(format!("{sql}\n  found    {found:?}\n  expected {expected:?}"));
        }
    }
    assert!(wrong.is_empty(), "backup: {has_backup}, {} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// The draft of the account has none.
fn draft_is_left(seen: &mut Seen) {
    seen.drafts.clear();
    seen.left.push(text("An unsent answer", &["the plan"]));
}

/// The message in the outbox became a draft.
fn message_is_left(seen: &mut Seen) {
    seen.waiting.clear();
    seen.left.push(text("Unsent", &[]));
}

/// These are the same with and without a backup.
const EITHER_WAY: [Case; 27] = [
    // What was written reads as it is.
    ("UPDATE draft SET markdown = CAST(markdown AS BLOB)", |_| {}),
    ("UPDATE draft SET subject = X'FF', to_list = 7, updated_at = 'x', files = 7", |_| {}),
    ("UPDATE left_draft SET markdown = CAST(markdown AS BLOB)", |_| {}),
    ("UPDATE template SET markdown = X'FF', files = X'00'", |_| {}),
    ("UPDATE template SET name = CAST(name AS BLOB)", |_| {}),
    ("UPDATE template SET name = X''", |seen| seen.templates = vec![text("Our offer", &["price.pdf"])]),
    ("UPDATE outbox SET subject = CAST(subject AS BLOB), state = 7, queued_at = 'x'", |_| {}),
    ("UPDATE outbox SET content_hash = CAST(content_hash AS TEXT)", |_| {}),
    ("UPDATE account SET signature = X'FF', label = 7, auth = X'00' WHERE email = 'me@example.com'", |_| {}),
    // Nobody knows which account it is of.
    ("UPDATE draft SET account_id = X'FF'", draft_is_left),
    ("UPDATE draft SET account_id = 99", draft_is_left),
    ("UPDATE outbox SET account_id = X'FF'", message_is_left),
    ("UPDATE outbox SET account_id = 99", message_is_left),
    // The row of a draft or template says which files it has.
    ("UPDATE draft_attachment SET draft_id = X'FF'", |_| {}),
    ("UPDATE draft_attachment SET draft_id = 99", |_| {}),
    ("UPDATE draft_attachment SET ord = X'FF'", |_| {}),
    ("UPDATE draft_attachment SET content_hash = 7", |_| {}),
    ("UPDATE left_draft_attachment SET draft_id = X'FF'", |_| {}),
    ("UPDATE left_draft_attachment SET draft_id = 99", |_| {}),
    ("UPDATE left_draft_attachment SET content_hash = 7", |_| {}),
    ("UPDATE template_file SET template_id = X'FF'", |_| {}),
    ("UPDATE template_file SET template_id = 99", |_| {}),
    ("UPDATE template_file SET position = X'FF', filename = CAST(filename AS BLOB)", |_| {}),
    // A message is whole without the originals of its pictures.
    ("UPDATE outbox_file SET outbox_id = X'FF'", |_| {}),
    ("UPDATE outbox_file SET outbox_id = 99", |_| {}),
    ("UPDATE outbox_file SET content_hash = 7", |_| {}),
    ("UPDATE snooze SET returned_at = X'FF'", |_| {}),
];

/// These have what a backup knows.
const ONLY_WITH_BACKUP: [Case; 12] = [
    ("UPDATE outbox SET content_hash = 7", |seen| {
        seen.waiting.clear();
        seen.lost.outgoing_messages = 1;
    }),
    ("UPDATE outbox SET content_hash = X'FF'", |seen| {
        seen.waiting.clear();
        seen.lost.outgoing_messages = 1;
    }),
    ("UPDATE rule SET account_id = X'FF'", |seen| {
        seen.rules.clear();
        seen.without.rules = 1;
    }),
    // Without a condition, or with another text or folder, it would act on
    // mail it is not meant for.
    ("UPDATE rule_condition SET text = X'FF'", |seen| seen.rules = vec![false]),
    ("UPDATE rule_condition SET rule_id = 99", |seen| {
        seen.rules.clear();
        seen.unusable = 1;
    }),
    ("UPDATE rule_action SET rule_id = X'FF'", |seen| {
        seen.rules.clear();
        seen.unusable = 1;
    }),
    ("UPDATE rule_action SET mailbox_id = X'FF'", |seen| seen.rules = vec![false]),
    ("UPDATE mailbox SET name = X'FF' WHERE name = 'Work/Bills'", |seen| seen.rules = vec![false]),
    ("UPDATE snooze SET until = X'FF'", |seen| {
        seen.snoozes = 0;
        seen.without.snoozes = 1;
    }),
    ("UPDATE snooze SET thread_id = 99", |seen| {
        seen.snoozes = 0;
        seen.without.snoozes = 1;
    }),
    ("UPDATE account_address SET account_id = X'FF'", |seen| seen.without.aliases = 1),
    ("UPDATE invite_answer SET account_id = X'FF'", |seen| seen.without.invite_answers = 1),
];

/// Whatever makes no sense in a row, what was written stays: the text as it is
/// in the row, a draft or an unsent message without an account where
/// nothing says which one, and the files that the row of the draft lists.
#[test]
fn a_senseless_value_costs_nothing_that_was_written() {
    check(&EITHER_WAY, false);
    check(&EITHER_WAY, true);
}

/// What cannot be made out is counted, unless a backup knows it.
#[test]
fn what_a_senseless_value_costs_is_told() {
    check(&ONLY_WITH_BACKUP, false);
    check(&ONLY_WITH_BACKUP.map(|(sql, _)| -> Case { (sql, |_| {}) }), true);
}

/// Words and addresses that make no sense cost what has them, which is counted.
#[test]
fn what_cannot_be_used_is_counted() {
    let cases: [Case; 4] = [
        ("UPDATE rule SET match_mode = X'FF'", |seen| seen.rules.clear()),
        ("UPDATE account_address SET email = X'FF'", |_| {}),
        ("UPDATE invite_answer SET answer = X'FF'", |_| {}),
        ("UPDATE saved_search SET sort = X'FF'", |_| {}),
    ];
    for (sql, change) in cases {
        let mut expected = Seen { unusable: 1, ..all() };
        change(&mut expected);
        assert_eq!(recovered(sql, false), expected, "{sql}");
    }
}

/// A rule of an account that is not there, where every account was read, is
/// counted with that account.
#[test]
fn things_of_an_account_that_is_not_there_are_told() {
    let missing = |seen: &mut Seen| {
        seen.rules.clear();
        (seen.without.accounts, seen.without.rules) = (1, 1);
    };
    check(&[("UPDATE rule SET account_id = 99", missing)], false);
    check(&[("UPDATE rule SET account_id = 99", missing)], true);
}

/// A database from before the lists of files: a file that says nowhere whose it
/// is, or not which it is, is told as lost.
#[test]
fn a_file_that_no_list_has_is_told() {
    for damage in ["draft_id = X'FF'", "draft_id = 99", "content_hash = 7"] {
        let (_dir, places, store) = start();
        store.close().unwrap();
        garble(&places, "UPDATE draft SET files = NULL");
        garble(&places, &format!("UPDATE draft_attachment SET {damage}"));
        spoil_tables(Store::open(&places.store).unwrap(), &places.store, &["mailbox_message"]);
        let report = recover_keeping_unsent(&places, NOW, &mut |_| None).unwrap();
        assert_eq!(LostParts::of(&report.lost).draft_attachments, 1, "{damage}");
    }
}

/// A store with such a row is still backed up, with everything that makes
/// sense and the draft that does not say whose it is.
#[test]
fn a_backup_is_made_all_the_same() {
    let dir = tempfile::tempdir().unwrap();
    let places = super::recovery::tests::places(dir.path());
    full_store(&places.store).close().unwrap();
    garble(&places, "UPDATE draft SET account_id = X'FF'");
    garble(&places, "UPDATE draft_attachment SET ord = X'FF'");
    let store = Store::open(&places.store).unwrap();
    store.back_up_now(&places.backups, NOW).unwrap();
    let backup = super::format::Backup::read(&super::automatic_backups(&places.backups)[0].path).unwrap();
    let drafts: Vec<(&str, usize)> =
        backup.data.left_drafts.iter().map(|draft| (draft.markdown.as_str(), draft.attachments.len())).collect();
    assert_eq!(drafts, [("Written before it went", 1), ("An unsent answer", 1)]);
}
