//! Tests of the files a recovery gives back to what was written in an account
//! that nobody can name: the originals of the pictures of an unsent message, and
//! the files of its drafts.

use super::fixture::{raw, NOW};
use super::omissions::LostParts;
use super::recovery::tests::{spoil_middle, spoil_tables};
use super::recovery::{recover_keeping_unsent, RecoveryPlaces, RecoveryReport};
use super::recovery_unplaced_tests::{left, start, unsent, waiting};
use super::recovery_value_tests::garble;
use crate::{AccountId, AttachedFile, NewOutgoing, Store};

/// Why the unsent message of [`super::fixture::full_store`] becomes a draft: the
/// changes that make it so.
const NOT_SENDABLE: [&[&str]; 3] = [
    // It is of an account whose address no backup knows.
    &["INSERT INTO account (id, email) VALUES (3, 'broken')", "UPDATE outbox SET account_id = 3"],
    // It does not say of which it is.
    &["UPDATE outbox SET account_id = X'FF'"],
    // Its sender is none.
    &["UPDATE outbox SET mail_from = 'broken'"],
];

/// Values that make no sense in the row of the original.
const GARBLED: [&str; 5] = [
    "UPDATE outbox_file SET outbox_id = X'FF'",
    "UPDATE outbox_file SET outbox_id = 99",
    "UPDATE outbox_file SET content_hash = 7",
    "UPDATE outbox_file SET place = X'FF'",
    "UPDATE outbox_file SET inline_cid = X'FF'",
];

/// What the message had when it was made a draft: its bytes, and the names and
/// bytes of its originals.
type Asked = Vec<(Option<Vec<u8>>, Vec<(String, Option<Vec<u8>>)>)>;

/// The message as it is when nothing of it is missing.
fn whole() -> Asked {
    vec![(Some(raw("outgoing")), vec![("photo.heic".into(), Some(b"the whole photo".to_vec()))])]
}

/// Recover, and check that nothing waits to be sent and that the message is a
/// draft. Returns what it was made of and the report.
fn recover(places: &RecoveryPlaces, case: &str) -> (Asked, RecoveryReport) {
    let mut asked = Vec::new();
    let report = recover_keeping_unsent(places, NOW, &mut |message| {
        let files = message.files.iter().map(|file| (file.filename.clone(), file.data.clone())).collect();
        asked.push((message.raw.clone(), files));
        Some(unsent(message))
    })
    .unwrap();
    let store = Store::open(&places.store).unwrap();
    assert_eq!(waiting(&store), Vec::<String>::new(), "{case}: never sent by itself");
    let drafts = left(&store).into_iter().filter(|(text, _)| text == "Unsent").count();
    assert_eq!(drafts, 1, "{case}");
    (asked, report)
}

/// The list of originals cannot be read: a backup says which the message had,
/// by its permanent key, or by its bytes and envelope if it has none.
#[test]
fn an_unsent_message_gets_the_list_of_its_originals_from_a_backup() {
    for changes in NOT_SENDABLE {
        for has_key in [true, false] {
            // Without a key only the envelope says which it is.
            if !has_key && changes == NOT_SENDABLE[2] {
                continue;
            }
            let case = format!("{changes:?}, key: {has_key}");
            let (_dir, places, mut store) = start();
            if !has_key {
                store.write(|tx| Ok(tx.execute("UPDATE outbox SET key = ''", [])?)).unwrap();
            }
            store.back_up_now(&places.backups, NOW - 40).unwrap();
            drop(store);
            changes.iter().for_each(|sql| garble(&places, sql));
            store = Store::open(&places.store).unwrap();
            spoil_tables(store, &places.store, &["outbox_file"]);
            let (asked, report) = recover(&places, &case);
            assert_eq!(asked, whole(), "{case}");
            assert!(report.lost.is_empty(), "{case}: {report:?}");
        }
    }
}

/// The row of the original makes no sense. A backup from before says what it was,
/// also when a newer one has it as it is now; without one the original is told
/// as lost.
#[test]
fn an_original_that_makes_no_sense_comes_from_a_backup_or_is_told() {
    for (at, changes) in NOT_SENDABLE.into_iter().enumerate() {
        // All of them once, and each reason for the draft.
        for garbled in &GARBLED[..if at == 0 { GARBLED.len() } else { 1 }] {
            for backups in 0..=2 {
                let case = format!("{changes:?}, {garbled}, backups: {backups}");
                let (_dir, places, store) = start();
                if backups > 0 {
                    store.back_up_now(&places.backups, NOW - 40).unwrap();
                }
                spoil_tables(store, &places.store, &[]);
                changes.iter().for_each(|sql| garble(&places, sql));
                garble(&places, garbled);
                let store = Store::open(&places.store).unwrap();
                if backups > 1 {
                    store.back_up_now(&places.backups, NOW - 30).unwrap();
                }
                spoil_tables(store, &places.store, &["mailbox_message"]);
                let (asked, report) = recover(&places, &case);
                let lost = LostParts::of(&report.lost);
                if backups > 0 {
                    assert_eq!((asked, lost), (whole(), LostParts::default()), "{case}");
                } else {
                    assert_eq!(asked[0].0, whole()[0].0, "{case}");
                    assert_eq!(lost, LostParts { draft_attachments: 1, ..LostParts::default() }, "{case}");
                }
            }
        }
    }
}

/// The original itself is nowhere: the draft has the picture as it was to be
/// sent, and that the original is missing is told.
#[test]
fn an_original_that_is_nowhere_is_told() {
    for changes in NOT_SENDABLE {
        for has_backup in [false, true] {
            let case = format!("{changes:?}, backup: {has_backup}");
            let (_dir, places, store) = start();
            let photo = store.blobs.path_of(&crate::ContentHash::of(b"the whole photo"));
            std::fs::remove_file(photo).unwrap();
            if has_backup {
                store.back_up_now(&places.backups, NOW - 40).unwrap();
            }
            spoil_tables(store, &places.store, &["mailbox_message"]);
            changes.iter().for_each(|sql| garble(&places, sql));
            let (asked, report) = recover(&places, &case);
            assert_eq!(asked, [(Some(raw("outgoing")), vec![])], "{case}");
            let expected = LostParts { draft_attachments: 1, ..LostParts::default() };
            assert_eq!(LostParts::of(&report.lost), expected, "{case}");
        }
    }
}

/// The drafts of such an account keep their files when the list of files cannot
/// be read, whether or not their own rows have one too.
#[test]
fn drafts_of_an_account_nobody_can_name_keep_their_files() {
    for change in ["UPDATE draft SET account_id = 3", "UPDATE draft SET account_id = X'FF'"] {
        for has_list in [true, false] {
            let case = format!("{change}, list: {has_list}");
            let (_dir, places, store) = start();
            if !has_list {
                store.write(|tx| Ok(tx.execute_batch("UPDATE draft SET files = NULL")?)).unwrap();
            }
            store.back_up_now(&places.backups, NOW - 40).unwrap();
            spoil_tables(store, &places.store, &["draft_attachment", "left_draft_attachment"]);
            garble(&places, "INSERT INTO account (id, email) VALUES (3, 'broken')");
            garble(&places, change);
            let report = recover_keeping_unsent(&places, NOW, &mut |message| Some(unsent(message))).unwrap();
            assert!(report.lost.is_empty(), "{case}: {report:?}");
            let store = Store::open(&places.store).unwrap();
            let expected = [
                ("Written before it went".to_string(), vec!["left behind".to_string()]),
                ("An unsent answer".to_string(), vec!["the plan".to_string()]),
            ];
            assert_eq!(left(&store), expected, "{case}");
            assert_eq!(waiting(&store), ["On its way"], "{case}");
        }
    }
}

/// Queue another message with a photo of the same name and bytes. Inputs: the
/// store and its subject.
fn queue_alike(store: &Store, subject: &str) {
    let photo = AttachedFile {
        inline_cid: None,
        place: 0,
        filename: "photo.heic".into(),
        mime: "image/heic".into(),
        reduce_file_size: true,
        data: Some(b"the whole photo".to_vec()),
    };
    let message = NewOutgoing {
        account: AccountId(1),
        raw: &raw(subject),
        mail_from: "me@example.com",
        rcpt_to: &["friend@example.org".to_string()],
        subject,
        thread_anchor: None,
        preview: &"Long text. ".repeat(40),
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[photo],
    };
    store.enqueue_outgoing(&message, NOW - 4, 0).unwrap();
}

/// That another message has the same photo says nothing about the one of a draft:
/// it is told as lost unless a backup gave it back to the message it is of.
#[test]
fn a_photo_that_another_message_has_too_is_told_as_lost() {
    /// What the backup has.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum InBackup {
        /// There is none.
        Nothing,
        /// The other message only, whose list is whole.
        Other,
        /// Both.
        Both,
    }
    let backups = [InBackup::Nothing, InBackup::Other, InBackup::Both];
    // What else is damaged in the row of the photo.
    let damages = ["", ", content_hash = X'00'", ", place = X'FF'", ", filename = X'FF'"];
    for (in_backup, damage) in backups.into_iter().flat_map(|one| damages.map(|damage| (one, damage))) {
        let case = format!("{in_backup:?}{damage}");
        let (_dir, places, store) = start();
        queue_alike(&store, "alike");
        match in_backup {
            InBackup::Nothing => {}
            InBackup::Other => {
                let mine = "SELECT id FROM outbox WHERE subject = 'On its way'";
                let away = format!("UPDATE outbox SET key = 'another' WHERE id = ({mine})");
                store.write(|tx| Ok(tx.execute(&away, [])?)).unwrap();
                store.back_up_now(&places.backups, NOW - 3).unwrap();
                let back = format!("UPDATE outbox SET key = 'its own' WHERE id = ({mine})");
                store.write(|tx| Ok(tx.execute(&back, [])?)).unwrap();
            }
            InBackup::Both => drop(store.back_up_now(&places.backups, NOW - 3).unwrap()),
        }
        spoil_tables(store, &places.store, &["mailbox_message"]);
        garble(&places, "UPDATE outbox SET mail_from = 'broken' WHERE subject = 'On its way'");
        garble(&places, &format!("UPDATE outbox_file SET outbox_id = 99{damage} WHERE outbox_id = 1"));
        let mut asked = Vec::new();
        let report = recover_keeping_unsent(&places, NOW, &mut |message| {
            asked.push(message.files.len());
            Some(unsent(message))
        })
        .unwrap();
        let has_it = usize::from(in_backup == InBackup::Both);
        assert_eq!(asked, [has_it], "{case}");
        let expected = LostParts { draft_attachments: 1 - has_it, ..LostParts::default() };
        assert_eq!(LostParts::of(&report.lost), expected, "{case}");
        let store = Store::open(&places.store).unwrap();
        assert_eq!(waiting(&store), ["alike"], "{case}");
    }
}

/// The list of messages has a gap, and a backup gives back one that is in it, with
/// the same photo. The row of that photo is there and names it, so it is not the
/// one whose message nobody can tell.
#[test]
fn a_photo_of_a_message_that_could_not_be_read_is_not_another_ones() {
    for is_known in [false, true] {
        let (_dir, places, store) = start();
        for number in 0..60 {
            queue_alike(&store, &format!("alike {number}"));
        }
        if !is_known {
            store.back_up_now(&places.backups, NOW - 3).unwrap();
        }
        queue_alike(&store, "newest");
        if is_known {
            store.back_up_now(&places.backups, NOW - 3).unwrap();
        }
        spoil_middle(store, &places.store, "outbox");
        garble(&places, "UPDATE outbox SET mail_from = 'broken' WHERE id = 62");
        garble(&places, "UPDATE outbox_file SET outbox_id = X'FF' WHERE outbox_id = 62");
        let mut asked = Vec::new();
        let report = recover_keeping_unsent(&places, NOW, &mut |message| {
            asked.push((message.item.subject.clone(), message.files.len()));
            Some(unsent(message))
        })
        .unwrap();
        assert_eq!(asked, [("newest".to_string(), usize::from(is_known))]);
        let expected = LostParts { draft_attachments: usize::from(!is_known), ..LostParts::default() };
        assert_eq!(LostParts::of(&report.lost), expected, "known: {is_known}");
        assert_eq!(waiting(&Store::open(&places.store).unwrap()).len(), 61, "known: {is_known}");
    }
}

/// A message has the same photo twice, and the row of one does not say any more whose
/// it is. A backup gives that one back, so none is lost.
#[test]
fn a_photo_that_is_there_twice_is_given_back_once() {
    for stray in [0, 1] {
        let (_dir, places, store) = start();
        let again = "INSERT INTO outbox_file (outbox_id, ord, inline_cid, place, filename, mime, reduce_file_size,
                                              content_hash)
                     SELECT outbox_id, 1, inline_cid, 1, filename, mime, reduce_file_size, content_hash
                     FROM outbox_file";
        assert_eq!(store.write(|tx| Ok(tx.execute(again, [])?)).unwrap(), 1);
        store.back_up_now(&places.backups, NOW - 3).unwrap();
        spoil_tables(store, &places.store, &["mailbox_message"]);
        garble(&places, "UPDATE outbox SET mail_from = 'broken'");
        garble(&places, &format!("UPDATE outbox_file SET outbox_id = 99 WHERE place = {stray}"));
        let mut asked = Vec::new();
        let report = recover_keeping_unsent(&places, NOW, &mut |message| {
            asked.push(message.files.iter().map(|file| file.place).collect::<Vec<_>>());
            Some(unsent(message))
        })
        .unwrap();
        assert_eq!(asked, [[0, 1]], "{stray}");
        assert_eq!(LostParts::of(&report.lost), LostParts::default(), "{stray}");
    }
}
