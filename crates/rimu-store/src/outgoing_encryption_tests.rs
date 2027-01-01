//! Tests of what the store keeps of outgoing mail that is to be encrypted.

use super::*;
use crate::{AccountId, AttachedFile, DraftContent, NewOutgoing, NewPgpKey, OutgoingSigning, TakenDraft};

/// A store with one account. Returns its folder, the store and the account.
fn store() -> (tempfile::TempDir, Store, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("gleb@work.example", "Work").unwrap();
    (dir, store, account)
}

/// Queue a message that is to be encrypted, due at once.
///
/// Inputs: the store, the account and the way. Returns its outbox id.
fn queue(store: &Store, account: AccountId, encrypt: Option<OutgoingEncryption>) -> OutboxId {
    let message = NewOutgoing {
        account,
        raw: b"Subject: The offer\r\n\r\nThe door code is 4471.\r\n",
        mail_from: "gleb@work.example",
        rcpt_to: &["anna@petrova.example".to_string()],
        subject: "The offer",
        thread_anchor: None,
        preview: "The door code is 4471.",
        encrypt,
        sign: None,
        footer: Some("-- \nGleb"),
        marks: None,
        files: &[AttachedFile {
            inline_cid: None,
            place: 0,
            filename: "plan.png".into(),
            mime: "image/png".into(),
            reduce_file_size: true,
            data: Some(b"plan".to_vec()),
        }],
    };
    store.enqueue_outgoing(&message, 100, 0).unwrap()
}

#[test]
fn every_way_reads_back_and_an_unknown_one_is_an_error() {
    for way in OutgoingEncryption::ALL {
        assert_eq!(OutgoingEncryption::parse(way.as_str()).unwrap(), way);
    }
    assert!(OutgoingEncryption::parse("rot13").is_err());
}

#[test]
fn a_message_keeps_how_it_is_to_be_encrypted_and_becomes_what_was_sent() {
    let (dir, store, account) = store();
    let id = queue(&store, account, Some(OutgoingEncryption::Pgp));
    let plain = queue(&store, account, None);
    assert_eq!(store.outgoing_encryption(id).unwrap(), Some(OutgoingEncryption::Pgp));
    assert_eq!(store.outgoing(id).unwrap().unwrap().encrypt, Some(OutgoingEncryption::Pgp));
    assert_eq!(store.outgoing_encryption(plain).unwrap(), None);
    store.cancel_outgoing(plain).unwrap();

    assert!(!store.mark_outgoing_sent_encrypted(id, b"cipher", "[...]", true).unwrap(), "not claimed");
    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.outgoing_raw(id).unwrap().ends_with(b"4471.\r\n"), "readable until the server has it");
    assert_eq!(store.outgoing(id).unwrap().unwrap().subject, "The offer");
    assert!(store.mark_outgoing_sent_encrypted(id, b"cipher", "[...]", true).unwrap());
    assert_eq!(store.outgoing_raw(id).unwrap(), b"cipher");
    let item = store.outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.preview.as_str()), (OutboxState::Sent, ""));
    assert_eq!(store.outgoing_footer(id).unwrap(), None);
    // The copy for Sent waits, also after a restart.
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    let waiting = store.outgoing_awaiting_copy(account).unwrap();
    assert_eq!(waiting.iter().map(|item| item.subject.as_str()).collect::<Vec<_>>(), ["[...]"]);
    // Neither the readable message nor its file stays on the disk.
    let files = walk(dir.path());
    assert!(!files.iter().any(|bytes| bytes.windows(4).any(|part| part == b"4471") && bytes.starts_with(b"Subject")));
    store.finish_outgoing(id).unwrap();
}

/// The content of every file under a folder.
fn walk(dir: &std::path::Path) -> Vec<Vec<u8>> {
    let entries = std::fs::read_dir(dir).unwrap().map(|entry| entry.unwrap().path());
    entries.flat_map(|path| if path.is_dir() { walk(&path) } else { vec![std::fs::read(&path).unwrap()] }).collect()
}

#[test]
fn a_message_of_a_way_this_build_does_not_know_is_never_read_as_readable() {
    let (_dir, store, account) = store();
    let id = queue(&store, account, Some(OutgoingEncryption::Smime));
    store.write(|tx| Ok(tx.execute("UPDATE outbox SET encrypt = 'rot13'", [])?)).unwrap();
    assert!(store.outgoing_encryption(id).is_err());
}

#[test]
fn the_lock_of_a_draft_is_kept_wherever_the_draft_goes() {
    let (_dir, store, account) = store();
    let content = DraftContent {
        account,
        from: None,
        to: vec!["anna@petrova.example".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "The offer".into(),
        markdown: "The door code is 4471.".into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: true,
        may_hold_original: false,
        adds_signature: None,
    };
    let draft = store.save_draft(None, &content, 10).unwrap();
    assert!(store.draft(draft).unwrap().encrypt);

    // Taken back out of the outbox it is the cancelled message until the
    // lock is opened, which is a change like another.
    let id = queue(&store, account, Some(OutgoingEncryption::Pgp));
    let taken = TakenDraft { content: &content, answers: None, signed: None, footer: None, sent_copies: &[] };
    let back = store.take_outgoing_as_draft(id, &taken, 20).unwrap().unwrap();
    assert_eq!(store.draft_cancelled_sign(back).unwrap(), Some(None::<OutgoingSigning>));
    store.save_draft(Some(back), &content, 30).unwrap();
    assert!(store.draft_cancelled_sign(back).unwrap().is_some());
    store.save_draft(Some(back), &DraftContent { encrypt: false, ..content.clone() }, 40).unwrap();
    assert_eq!(store.draft_cancelled_sign(back).unwrap(), None);
    assert!(!store.draft(back).unwrap().encrypt);

    let left = store.keep_left_draft(None, &content, None, 50).unwrap();
    assert!(store.left_drafts().unwrap().iter().any(|draft| draft.id == left && draft.content.encrypt));
}

/// Store a key for Anna.
///
/// Inputs: the store, the key's fingerprint, where it is from, the date of
/// the mail that announced it and the time now.
fn save(store: &Store, fingerprint: &str, source: PgpKeySource, announced_at: i64, now: i64) -> bool {
    let key = NewPgpKey {
        fingerprint,
        key_ids: &[],
        email: "Anna@Petrova.Example",
        key: fingerprint.as_bytes(),
        source,
        announced_at,
    };
    store.save_pgp_key(&key, now, &|_| None).unwrap()
}

#[test]
fn the_keys_of_an_address_are_ordered_by_the_mail_that_announced_them() {
    let (_dir, store, _) = store();
    // The older mail is read later.
    assert!(save(&store, "FNEW", PgpKeySource::Autocrypt, 500, 1_000));
    assert!(save(&store, "FOLD", PgpKeySource::Autocrypt, 200, 2_000));
    let order = |store: &Store| -> Vec<(String, i64)> {
        let keys = store.pgp_keys_for("anna@petrova.example").unwrap();
        keys.into_iter().map(|key| (key.fingerprint, key.announced_at)).collect()
    };
    assert_eq!(order(&store), [("FNEW".to_string(), 500), ("FOLD".to_string(), 200)]);
    // An announcement seen again moves on, never back; a date ahead of the clock is now.
    assert!(!save(&store, "FNEW", PgpKeySource::Autocrypt, 100, 3_000), "nothing about the key changed");
    assert!(!save(&store, "FOLD", PgpKeySource::Autocrypt, 9_999, 3_000));
    assert_eq!(order(&store), [("FOLD".to_string(), 3_000), ("FNEW".to_string(), 500)]);
    assert!(store.pgp_keys_for("mira@petrova.example").unwrap().is_empty());
}

#[test]
fn a_learned_key_added_from_a_file_is_from_a_file_and_stays_so() {
    let (_dir, store, _) = store();
    save(&store, "FA", PgpKeySource::Autocrypt, 5, 10);
    assert!(save(&store, "FA", PgpKeySource::File, 20, 20));
    assert!(!save(&store, "FA", PgpKeySource::Autocrypt, 30, 30));
    assert_eq!(store.pgp_keys_for("anna@petrova.example").unwrap()[0].source, PgpKeySource::File);
}

#[test]
fn the_key_last_written_to_is_remembered() {
    let (_dir, store, _) = store();
    save(&store, "FA", PgpKeySource::Autocrypt, 5, 10);
    let used = [("ANNA@petrova.example".to_string(), "FA".to_string()), ("me@work.example".into(), "FME".into())];
    store.note_encrypted_to(&used, 40).unwrap();
    assert_eq!(store.pgp_keys_for("anna@petrova.example").unwrap()[0].encrypted_at, Some(40));
}
