//! Signing outgoing mail, lookups and Undo of Cancel: a lookup of
//! keys or certificates that was not complete is never taken for "none",
//! a message signed before migration 0045 keeps its signing through
//! Cancel and Undo, and a queued message has one sender. The keys are
//! made here or are the samples' own; the user's Keychain is not touched.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, CoreError, CredentialLookup, Draft, ExpectedSender, KeyWrap, OutgoingSigning,
    SharedSmimeIdentity, SignedForSending, SmimeIdentity,
};
use rimu_mime::{parse_message, signed_message, SignatureKind, SignedMessage};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxId};
use zeroize::Zeroizing;

const SMIME_READER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der");

/// The account's address: the one the sample certificate names.
const ME: &str = "reader@rimu.example";

/// A second sending address of the account, with no key or certificate.
const ALIAS: &str = "billing@rimu.example";

/// A time the sample certificate is valid at (15 January 2027).
const NOW: i64 = 1_800_000_000;

/// The sample certificate with a stand-in for its private key.
struct TestIdentity;

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        SMIME_READER
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// The account with an address.
///
/// Inputs: the core and the account's address, exactly as it was added.
/// Returns its id; panics when there is no such account.
fn acct(core: &Core, email: &str) -> AccountId {
    let accounts = core.store().accounts().unwrap();
    accounts.iter().find(|account| account.email == email).unwrap_or_else(|| panic!("no account {email}")).id
}

/// The sample certificate as an identity.
fn certificate() -> SharedSmimeIdentity {
    Arc::new(TestIdentity)
}

/// A core with one account that has a second sending address, as a run
/// of the app that read its keys and certificates and found none.
fn fixture() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    core.store().add_sender_address(account, ALIAS, "Billing").unwrap();
    assert!(core.set_pgp_secret_keys(&[], true));
    core.set_smime_identities(Vec::new());
    (dir, core, account)
}

/// A draft to Anna.
fn draft(account: AccountId, from: Option<&str>) -> Draft {
    Draft {
        account,
        from: from.map(str::to_string),
        to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Invoice".into(),
        markdown: "The invoice looks **right**.".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// Whether an answer about signing says the lookup could not tell.
fn is_unavailable<T: std::fmt::Debug>(answer: &Result<T, CoreError>, way: OutgoingSigning) -> bool {
    matches!(answer, Err(CoreError::SigningUnavailable(w)) if *w == way)
}

// Finding 1: an incomplete lookup is a failed one.

#[test]
fn stored_bytes_that_are_not_a_key_make_the_lookup_incomplete() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    // The store was read without an error, and what it holds for the
    // account is not a key (a damaged item, a form this version cannot
    // read).
    let complete = core.set_pgp_secret_keys(&[(acct(&core, ME), b"not a key".to_vec())], true);
    assert!(!complete);
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    assert!(is_unavailable(&core.signs_from(account, None), OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.send(&draft(account, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing waits to go out unsigned");

    // A good key for one account beside unreadable bytes for another:
    // the good one signs, and "none" is still not settled for the rest.
    core.store().add_account("other@rimu.example", "Other").unwrap();
    let key = generate_pgp_key("Reader", ME).unwrap();
    let stored = [(acct(&core, ME), key.secret.clone()), (acct(&core, "other@rimu.example"), b"junk".to_vec())];
    assert!(!core.set_pgp_secret_keys(&stored, true));
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Pgp));

    // Read in full, the alias is known to have no key and goes unsigned.
    assert!(core.set_pgp_secret_keys(&[(acct(&core, ME), key.secret)], true));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

#[test]
fn one_key_rejected_later_takes_the_lookup_back_to_failed() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_keys(&[(acct(&core, ME), key.secret)], true));
    // The account's key is replaced by bytes the core cannot take: the
    // old key is gone and the core no longer knows all the keys.
    assert!(!core.set_pgp_secret_key(acct(&core, ME), Some(b"not a key")));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    assert!(is_unavailable(&core.send(&draft(account, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    // Taking a key away on purpose is not a failed read.
    assert!(core.set_pgp_secret_keys(&[], true));
    assert!(!core.set_pgp_secret_key(acct(&core, ME), None));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
}

#[test]
fn a_keychain_identity_that_could_not_be_read_makes_the_lookup_incomplete() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    // The search worked; one mail identity was read (it names the
    // account's address) and another could not be.
    core.set_smime_identities_read(vec![certificate()], false);
    assert_eq!(core.smime_identities_lookup(), CredentialLookup::Failed);
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Smime));
    // The unreadable one may be the alias's: its mail is not queued unsigned.
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Smime));
    assert!(is_unavailable(&core.send(&draft(account, Some(ALIAS)), Duration::ZERO), OutgoingSigning::Smime));
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    // After a search in which everything was read, the alias has none.
    core.set_smime_identities_read(vec![certificate()], true);
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

#[test]
fn a_refresh_that_fails_is_never_seen_as_a_complete_lookup_that_found_nothing() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    core.set_smime_identities(vec![certificate()]);
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    // The Keychain is read again and again: the read fails, then works.
    let refresher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                core.set_smime_identities_read(Vec::new(), false);
                core.set_smime_identities_read(vec![certificate()], true);
            }
        })
    };
    // Meanwhile mail is queued. Whatever moment it meets, the answer is
    // "signed" or "cannot tell", never "unsigned".
    for _ in 0..3_000 {
        match core.signs_from(account, None) {
            Ok(Some(OutgoingSigning::Smime)) | Err(CoreError::SigningUnavailable(OutgoingSigning::Smime)) => {}
            other => panic!("the account's mail was judged unsigned during a failed refresh: {other:?}"),
        }
    }
    for _ in 0..40 {
        match core.send(&draft(account, None), Duration::ZERO) {
            Ok(id) => assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime)),
            Err(CoreError::SigningUnavailable(OutgoingSigning::Smime)) => {}
            Err(other) => panic!("{other:?}"),
        }
    }
    stop.store(true, Ordering::Relaxed);
    refresher.join().unwrap();
}

#[test]
fn replacing_all_pgp_keys_is_one_step_for_a_reader() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let key = generate_pgp_key("Reader", ME).unwrap();
    let stored = vec![(acct(&core, ME), key.secret)];
    assert!(core.set_pgp_secret_keys(&stored, true));
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    let refresher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                // A read in which the store failed, then one that worked.
                core.set_pgp_secret_keys(&[], false);
                core.set_pgp_secret_keys(&stored, true);
            }
        })
    };
    for _ in 0..3_000 {
        match core.signs_from(account, None) {
            Ok(Some(OutgoingSigning::Pgp)) | Err(CoreError::SigningUnavailable(OutgoingSigning::Pgp)) => {}
            other => panic!("judged unsigned while the keys were being read again: {other:?}"),
        }
    }
    stop.store(true, Ordering::Relaxed);
    refresher.join().unwrap();
}

// Finding 4: messages signed before migration 0045.

/// Queue a draft, claim it and sign it, then let the server refuse it:
/// a signed message waiting in the Outbox for a retry.
fn signed_and_refused(core: &Core, account: AccountId) -> OutboxId {
    let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, ME, NOW.max(now())).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    assert!(core.store().fail_outgoing(id, "550 5.7.1 refused", true).unwrap());
    id
}

/// The clock of this run, Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// Leave the outbox rows as a store of schema 44 has them after the
/// upgrade: a signed entry has `sign` cleared and nothing in `signed_as`,
/// which that version did not write and migration 0045 cannot fill in.
fn as_upgraded_from_schema_44(dir: &std::path::Path) {
    let db = rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap();
    db.execute("UPDATE outbox SET signed_as = NULL", []).unwrap();
}

#[test]
fn a_message_signed_before_the_upgrade_keeps_its_signing_through_cancel_and_undo() {
    for way in OutgoingSigning::ALL {
        let (dir, core, account) = fixture();
        match way {
            OutgoingSigning::Smime => core.set_smime_identities(vec![certificate()]),
            OutgoingSigning::Pgp => {
                let key = generate_pgp_key("Reader", ME).unwrap();
                assert!(core.set_pgp_secret_keys(&[(acct(&core, ME), key.secret)], true));
            }
        }
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let signed = signed_and_refused(&core, account);
        // A genuinely unsigned message beside it, queued before signing was on.
        core.set_sign_outgoing(account, None).unwrap();
        let plain = core.send(&draft(account, None), Duration::from_secs(600)).unwrap();
        as_upgraded_from_schema_44(dir.path());
        assert_eq!(core.store().outgoing_signing(signed).unwrap(), None, "as that version left it");

        // Cancel, then Undo, with signing off by now.
        let saved = core.outgoing_to_draft(signed).unwrap().expect("moved to Drafts");
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(Some(way)), "read from the message itself");
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(way), "{way:?}: it comes back to be signed");

        // What then goes to the server is signed.
        assert!(core.store().claim_outgoing(again).unwrap());
        let raw = core.store().outgoing_raw(again).unwrap();
        let SignedForSending::Signed(sent) = core.sign_for_sending(again, &raw, ME, NOW.max(now())).unwrap() else {
            panic!("{way:?}: not signed")
        };
        let kind = match way {
            OutgoingSigning::Smime => SignatureKind::Smime,
            OutgoingSigning::Pgp => SignatureKind::Pgp,
        };
        assert!(matches!(signed_message(&sent), Some(SignedMessage::Detached { kind: k, .. }) if k == kind));
        let text = String::from_utf8_lossy(&sent).into_owned();
        assert!(text.contains("Subject: Invoice\r\n") && text.contains("right"), "the message itself survived: {text}");

        // The unsigned control stays unsigned, even with signing on again.
        let saved = core.outgoing_to_draft(plain).unwrap().expect("moved to Drafts");
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(None));
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), None);
    }
}

/// A cancelled message's saved draft as the content a compose window
/// saves when it closes without an edit: the stored draft with the
/// choice to add the account's signature made.
///
/// Inputs: the core and the saved draft.
fn as_a_window_saves_it(core: &Core, saved: rimu_store::DraftId) -> rimu_store::DraftContent {
    let mut content = core.store().draft(saved).unwrap();
    content.adds_signature = Some(content.adds_signature.unwrap_or(false));
    content
}

#[test]
fn a_cancelled_message_saved_unchanged_keeps_its_signing_through_undo() {
    // What the message was queued with, and what the account says by the time of Undo.
    let cases = [
        (Some(OutgoingSigning::Pgp), None),
        (Some(OutgoingSigning::Smime), None),
        (Some(OutgoingSigning::Pgp), Some(OutgoingSigning::Smime)),
        (None, Some(OutgoingSigning::Pgp)),
        (None, Some(OutgoingSigning::Smime)),
    ];
    for (queued_with, setting_later) in cases {
        let (_dir, core, account) = fixture();
        core.set_smime_identities(vec![certificate()]);
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.set_sign_outgoing(account, queued_with).unwrap();
        let queued = core.send(&draft(account, None), Duration::from_secs(600)).unwrap();
        assert_eq!(core.store().outgoing_signing(queued).unwrap(), queued_with);

        // The setting changes, the message is cancelled, and its draft
        // is opened and closed without an edit: saved as it is, twice.
        core.set_sign_outgoing(account, setting_later).unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        for _ in 0..2 {
            let content = as_a_window_saves_it(&core, saved);
            assert_eq!(core.save_draft(Some(saved), &content, now()).unwrap(), saved);
        }
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(queued_with), "{queued_with:?}");
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), queued_with, "as before Cancel: {queued_with:?}");
    }
}

#[test]
fn a_cancelled_message_that_was_edited_is_sent_as_the_account_says() {
    type Edit = fn(&mut rimu_store::DraftContent);
    let edits: [(&str, Edit); 6] = [
        ("text", |content| content.markdown.push_str(" More.")),
        ("subject", |content| content.subject.push('!')),
        ("recipient", |content| content.cc.push("lena@studio.example".into())),
        ("sender", |content| content.from = Some(ME.to_uppercase())),
        ("file", |content| {
            content.attachments.push(rimu_store::DraftAttachment {
                filename: "a.txt".into(),
                mime: "text/plain".into(),
                inline_cid: None,
                reduce_file_size: false,
                data: b"a".to_vec(),
            });
        }),
        // The footer choice was made, and then changed by the user.
        ("footer", |content| content.adds_signature = Some(true)),
    ];
    for (what, edit) in edits {
        let (_dir, core, account) = fixture();
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.set_smime_identities(Vec::new());
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let queued = core.send(&draft(account, None), Duration::from_secs(600)).unwrap();
        core.set_sign_outgoing(account, None).unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");

        // Opened and closed: the footer choice is made. Then the edit.
        let opened = as_a_window_saves_it(&core, saved);
        core.save_draft(Some(saved), &opened, now()).unwrap();
        let mut edited = opened.clone();
        edit(&mut edited);
        core.save_draft(Some(saved), &edited, now()).unwrap();
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), None, "{what}: a draft like another");
        // Taking the edit back does not bring the old decision back.
        core.save_draft(Some(saved), &opened, now()).unwrap();
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), None, "{what}: reverted");
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), None, "{what}: as the account says now");
    }
}

/// A forwarded original as the core's forward draft carries it: the
/// plain text starts with the line a sent forward is split at.
fn forwarded_original() -> rimu_model::QuotedOriginal {
    rimu_model::QuotedOriginal {
        html: "<p>---------- Forwarded message ----------</p><p>The original</p>".into(),
        text: "---------- Forwarded message ----------\nThe original\n".into(),
    }
}

#[test]
fn a_footer_choice_that_changes_a_cancelled_forward_is_an_edit() {
    use rimu_store::{SignatureOptions, SignaturePlacement};
    const FOOTER: &str = "Reader of Rimu";
    // (the account's switch for forwards, the choice first saved, whether that changes the message)
    for (on_forwards, choice, is_edit) in [
        // The box ticked on a forward the account does not sign: a footer appears.
        (false, true, true),
        // What a window chooses by itself when it opens.
        (false, false, false),
        (true, true, false),
        // The box cleared on a forward the account signs: the footer goes.
        (true, false, true),
    ] {
        let (_dir, core, account) = fixture();
        core.set_smime_identities(Vec::new());
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.store().set_signature(account, FOOTER).unwrap();
        let at_end =
            SignatureOptions { on_new: false, on_replies: false, on_forwards, placement: SignaturePlacement::AtEnd };
        // Queued and cancelled while the account kept its footer in the
        // text: the message does not say what the box was, so the draft
        // has no choice stored. Then the account moves its footer to the
        // end, and the first choice saved is judged against its switch.
        let in_text = SignatureOptions { placement: SignaturePlacement::AfterText, ..at_end };
        core.store().set_signature_options(account, &in_text).unwrap();

        // A forward queued unsigned; then signing is turned on and it is cancelled.
        let mut forward = draft(account, None);
        forward.quoted = Some(forwarded_original());
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        assert_eq!(core.store().outgoing_signing(queued).unwrap(), None);
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let mut content = core.store().draft(saved).unwrap();
        assert!(content.quoted.is_some(), "a forward with its original");
        assert_eq!(content.adds_signature, None, "the message does not say");
        core.store().set_signature_options(account, &at_end).unwrap();

        // The first save of the draft is the footer choice alone.
        content.adds_signature = Some(choice);
        core.save_draft(Some(saved), &content, now()).unwrap();
        let kept = core.store().draft_cancelled_sign(saved).unwrap();
        assert_eq!(kept.is_none(), is_edit, "switch {on_forwards}, choice {choice}");

        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        let expected = if is_edit { Some(OutgoingSigning::Pgp) } else { None };
        assert_eq!(core.store().outgoing_signing(again).unwrap(), expected, "switch {on_forwards}, choice {choice}");
        let raw = String::from_utf8_lossy(&core.store().outgoing_raw(again).unwrap()).into_owned();
        // An edit is sent with the footer chosen; the same message again
        // has none after its original, as when it was queued.
        let footer = is_edit && choice;
        assert_eq!(raw.contains(FOOTER), footer, "the footer in what is queued: switch {on_forwards}, choice {choice}");
    }
}

#[test]
fn a_footer_choice_on_a_cancelled_reply_goes_by_the_switch_for_replies() {
    use rimu_store::{Flags, Location, MailboxRole, SignatureOptions, SignaturePlacement};
    const FOOTER: &str = "Reader of Rimu";
    const REQUEST: &[u8] = b"Message-ID: <ask@x>\r\nFrom: Anna <anna@studio.example>\r\nTo: me@example.com\r\n\
Subject: Breakdown\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nPlease send it.\r\n";
    // A reply carries its original too, and its footer follows the
    // switch for replies: the switch for forwards, set the other way
    // here, says nothing about it.
    for (choice, is_edit) in [(true, true), (false, false)] {
        let (_dir, core, account) = fixture();
        core.set_smime_identities(Vec::new());
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.store().set_signature(account, FOOTER).unwrap();
        let at_end = SignatureOptions {
            on_new: false,
            on_replies: false,
            on_forwards: true,
            placement: SignaturePlacement::AtEnd,
        };
        // Cancelled while the footer was kept in the text, so the draft
        // has no choice stored; see the forward's test above.
        let in_text = SignatureOptions { placement: SignaturePlacement::AfterText, ..at_end };
        core.store().set_signature_options(account, &in_text).unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let doc = core.ingest(&location, REQUEST).unwrap().doc_id;

        let reply = Draft { markdown: "Here it is.".into(), ..core.reply_draft(doc, false).unwrap() };
        assert!(reply.quoted.is_some(), "a reply carries its original");
        let queued = core.send(&reply, Duration::from_secs(600)).unwrap();
        assert_eq!(core.store().outgoing_signing(queued).unwrap(), None);
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let mut content = core.store().draft(saved).unwrap();
        assert_eq!(content.in_reply_to, Some(doc));
        assert_eq!(content.adds_signature, None, "the message does not say");
        core.store().set_signature_options(account, &at_end).unwrap();

        content.adds_signature = Some(choice);
        core.save_draft(Some(saved), &content, now()).unwrap();
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap().is_none(), is_edit, "choice {choice}");
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        let expected = if is_edit { Some(OutgoingSigning::Pgp) } else { None };
        assert_eq!(core.store().outgoing_signing(again).unwrap(), expected, "choice {choice}");
        let raw = String::from_utf8_lossy(&core.store().outgoing_raw(again).unwrap()).into_owned();
        assert_eq!(raw.contains(FOOTER), is_edit && choice, "the footer in what is queued, choice {choice}");
    }
}

/// The plain-text and HTML parts of a queued message, with `\n` line endings.
///
/// Inputs: the core and the outbox id.
fn both_parts(core: &Core, id: OutboxId) -> (String, String) {
    let raw = core.store().outgoing_raw(id).unwrap();
    let text = parse_message(&raw, &rimu_mime::no_extract).unwrap().body_text.replace("\r\n", "\n");
    let html = match rimu_mime::display_body(&raw) {
        Some(rimu_mime::DisplayBody::Html(html)) => html.replace("\r\n", "\n"),
        Some(rimu_mime::DisplayBody::Text(_)) | None => panic!("no HTML part"),
    };
    (text, html)
}

#[test]
fn a_footer_choice_made_before_queueing_survives_cancel_and_undo() {
    use rimu_store::{Flags, Location, MailboxRole, SignatureOptions, SignaturePlacement};
    const FOOTER: &str = "Reader of Rimu, +31 20 555 0100";
    const REQUEST: &[u8] = b"Message-ID: <ask@x>\r\nFrom: Anna <anna@studio.example>\r\nTo: me@example.com\r\n\
Subject: Breakdown\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nPlease send it.\r\n";
    // (a reply instead of a forward, the account's switch for that kind,
    //  the box as the user left it before queueing; `None` leaves it alone)
    let mut cases = Vec::new();
    for is_reply in [false, true] {
        for (switch, choice) in [(true, Some(false)), (false, Some(true)), (true, None), (false, None)] {
            cases.push((is_reply, switch, choice));
        }
    }
    for (is_reply, switch, choice) in cases {
        // Undo right away, or after the draft was saved as a window that
        // opened and closed without an edit leaves it.
        for saved_unchanged in [false, true] {
            let what = format!("reply {is_reply}, switch {switch}, choice {choice:?}, saved {saved_unchanged}");
            let (_dir, core, account) = fixture();
            core.set_smime_identities(Vec::new());
            let key = generate_pgp_key("Reader", ME).unwrap();
            assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
            core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
            core.store().set_signature(account, FOOTER).unwrap();
            let options = SignatureOptions {
                on_new: false,
                on_replies: switch,
                on_forwards: switch,
                placement: SignaturePlacement::AtEnd,
            };
            core.store().set_signature_options(account, &options).unwrap();
            let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
            let doc = core.ingest(&location, REQUEST).unwrap().doc_id;

            let started =
                if is_reply { core.reply_draft(doc, false).unwrap() } else { core.forward_draft(doc).unwrap() };
            let message = Draft {
                to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
                markdown: "Here it is.".into(),
                adds_signature: choice,
                ..started
            };
            let queued = core.send(&message, Duration::from_secs(600)).unwrap();
            let original = both_parts(&core, queued);
            let has_footer = choice.unwrap_or(switch);
            assert_eq!(original.0.contains(FOOTER), has_footer, "{what}: the text part as queued");
            assert_eq!(original.1.contains(FOOTER), has_footer, "{what}: the HTML part as queued");

            let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
            let content = core.store().draft(saved).unwrap();
            assert_eq!(content.adds_signature, Some(has_footer), "{what}: the box of the reopened draft");
            if saved_unchanged {
                core.save_draft(Some(saved), &content, now()).unwrap();
                core.save_draft(Some(saved), &content, now()).unwrap();
            }
            let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
            assert_eq!(both_parts(&core, again), original, "{what}: both parts as they were queued");
            assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "{what}");
        }
    }
}

#[test]
fn the_footer_a_message_was_queued_with_comes_back_whole_and_as_it_was() {
    use rimu_store::{Flags, Location, MailboxRole, SignatureOptions, SignaturePlacement};
    // The original has a signature of its own under the conventional line.
    const REQUEST: &[u8] = b"Message-ID: <ask@x>\r\nFrom: Anna <anna@studio.example>\r\nTo: me@example.com\r\n\
Subject: Breakdown\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nPlease send it.\r\n\r\n-- \r\nAnna, Studio\r\n";
    const NEW_FOOTER: &str = "New contact";
    /// How often a line is in a text.
    fn count(text: &str, line: &str) -> usize {
        text.matches(line).count()
    }
    let mut cases = Vec::new();
    for is_reply in [false, true] {
        // One line, and two lines with the conventional line between them.
        for footer in [["Footer test", "Footer test"], ["Footer test", "Other contact"]] {
            // The account's footer is changed after the message was queued.
            for footer_changed in [false, true] {
                // Undo right away, or after an unchanged save.
                for saved_unchanged in [false, true] {
                    cases.push((is_reply, footer, footer_changed, saved_unchanged));
                }
            }
        }
    }
    for (is_reply, lines, footer_changed, saved_unchanged) in cases {
        let what = format!("reply {is_reply}, footer {lines:?}, changed {footer_changed}, saved {saved_unchanged}");
        let footer =
            if lines[0] == lines[1] { lines[0].to_string() } else { format!("{}\n\n-- \n{}", lines[0], lines[1]) };
        let (_dir, core, account) = fixture();
        core.set_smime_identities(Vec::new());
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        core.store().set_signature(account, &footer).unwrap();
        let options = SignatureOptions {
            on_new: false,
            on_replies: false,
            on_forwards: false,
            placement: SignaturePlacement::AtEnd,
        };
        core.store().set_signature_options(account, &options).unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let doc = core.ingest(&location, REQUEST).unwrap().doc_id;
        let started = if is_reply { core.reply_draft(doc, false).unwrap() } else { core.forward_draft(doc).unwrap() };
        let message = Draft {
            to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
            markdown: "Here it is.".into(),
            ..started
        };

        // The message without the footer, to compare with.
        let unsigned =
            core.send(&Draft { adds_signature: Some(false), ..message.clone() }, Duration::from_secs(600)).unwrap();
        let bare = both_parts(&core, unsigned);
        assert!(bare.0.contains("Anna, Studio") && !bare.0.contains(lines[0]), "{what}: {}", bare.0);
        let left = core.outgoing_to_draft(unsigned).unwrap().expect("moved to Drafts");
        core.store().delete_draft(left).unwrap();

        // Queued with the box ticked.
        let queued =
            core.send(&Draft { adds_signature: Some(true), ..message.clone() }, Duration::from_secs(600)).unwrap();
        let original = both_parts(&core, queued);
        for line in lines {
            let expected = if lines[0] == lines[1] { 1 } else { count(&footer, line) };
            assert_eq!(count(&original.0, line), expected, "{what}: {line} in the text part as queued");
            assert_eq!(count(&original.1, line), expected, "{what}: {line} in the HTML part as queued");
        }
        if footer_changed {
            core.store().set_signature(account, NEW_FOOTER).unwrap();
        }

        // Cancel and Undo without an edit: both parts exactly as queued.
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let content = core.store().draft(saved).unwrap();
        assert_eq!(content.adds_signature, Some(true), "{what}: the box of the cancelled draft");
        let quoted = content.quoted.clone().expect("the original");
        assert!(!quoted.text.contains(lines[0]) && !quoted.html.contains(lines[0]), "{what}: {quoted:?}");
        if saved_unchanged {
            core.save_draft(Some(saved), &content, now()).unwrap();
        }
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(both_parts(&core, again), original, "{what}: both parts as they were queued");
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "{what}");

        // Cancel, clear the box, Undo: the whole footer is gone and the
        // original, with its own signature, is as in a message never signed.
        let saved = core.outgoing_to_draft(again).unwrap().expect("moved to Drafts");
        let mut content = core.store().draft(saved).unwrap();
        assert_eq!(content.adds_signature, Some(true), "{what}");
        content.adds_signature = Some(false);
        core.save_draft(Some(saved), &content, now()).unwrap();
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), None, "{what}: an edit");
        let cleared = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(both_parts(&core, cleared), bare, "{what}: nothing of the footer is left");

        // The control: ticking it again is an edit, and an edited
        // message gets the footer the account has now.
        let saved = core.outgoing_to_draft(cleared).unwrap().expect("moved to Drafts");
        let mut content = core.store().draft(saved).unwrap();
        assert_eq!(content.adds_signature, Some(false), "{what}");
        content.adds_signature = Some(true);
        core.save_draft(Some(saved), &content, now()).unwrap();
        let edited = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        let parts = both_parts(&core, edited);
        if footer_changed {
            assert!(parts.0.contains(NEW_FOOTER) && parts.1.contains(NEW_FOOTER), "{what}: {}", parts.0);
            assert!(!parts.0.contains(lines[0]) && !parts.1.contains(lines[0]), "{what}: {}", parts.0);
        } else {
            assert_eq!(parts, original, "{what}: the same footer again");
        }
    }
}

#[test]
fn a_footer_choice_that_reaches_no_message_is_not_an_edit() {
    use rimu_store::{SignatureOptions, SignaturePlacement};
    // Where the core adds no footer itself, the choice changes nothing
    // of the message: no quoted original, a signature kept in the text,
    // or no signature at all.
    for (what, quoted, placement, signature) in [
        ("no quoted original", false, SignaturePlacement::AtEnd, "Reader of Rimu"),
        ("signature in the text", true, SignaturePlacement::AfterText, "Reader of Rimu"),
        ("no signature", true, SignaturePlacement::AtEnd, " "),
    ] {
        let (_dir, core, account) = fixture();
        core.set_smime_identities(Vec::new());
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
        core.store().set_signature(account, signature).unwrap();
        let options = SignatureOptions { on_new: false, on_replies: false, on_forwards: false, placement };
        core.store().set_signature_options(account, &options).unwrap();
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let mut message = draft(account, None);
        if quoted {
            message.quoted = Some(forwarded_original());
        }
        let queued = core.send(&message, Duration::from_secs(600)).unwrap();
        core.set_sign_outgoing(account, None).unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let mut content = core.store().draft(saved).unwrap();
        content.adds_signature = Some(true);
        core.save_draft(Some(saved), &content, now()).unwrap();
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(Some(OutgoingSigning::Pgp)), "{what}");
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "{what}");
    }
}

// Finding 7: one sender for the header, the envelope and the decision.

#[test]
fn the_header_the_envelope_and_the_signing_decision_agree_while_the_default_changes() {
    let (_dir, core, account) = fixture();
    // The account's own address has a certificate and the alias has not,
    // so the decision shows which address it was made for.
    core.set_smime_identities(vec![certificate()]);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    let switcher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                core.store().set_default_sender(account, ALIAS).unwrap();
                core.store().set_default_sender(account, ME).unwrap();
            }
        })
    };
    let mut seen = std::collections::HashSet::new();
    for _ in 0..60 {
        // No address chosen: the default, whichever it is at that moment.
        let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
        let item = core.store().outgoing(id).unwrap().unwrap();
        let raw = core.store().outgoing_raw(id).unwrap();
        let from = parse_message(&raw, &rimu_mime::no_extract)
            .unwrap()
            .from
            .first()
            .and_then(|address| address.email.clone())
            .unwrap();
        assert_eq!(from, item.mail_from, "From and the envelope sender are one address");
        let expected = (item.mail_from == ME).then_some(OutgoingSigning::Smime);
        assert_eq!(core.store().outgoing_signing(id).unwrap(), expected, "decided for {}", item.mail_from);
        seen.insert(item.mail_from);
    }
    stop.store(true, Ordering::Relaxed);
    switcher.join().unwrap();
    assert!(!seen.is_empty());
}

// An account added after the keys were read.

#[test]
fn an_account_added_after_the_keys_were_read_is_not_judged_before_its_store_is_read() {
    let (_dir, core, first) = fixture();
    // The app read the one account there was: complete, no keys.
    assert!(core.set_pgp_secret_keys_of(&[], &[acct(&core, ME)]));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);

    // An account is added; its key store (which may hold a key from an
    // earlier time the account was here) has not been read.
    const NEW: &str = "new@rimu.example";
    let added = core.store().add_account(NEW, "New").unwrap();
    core.set_sign_outgoing(added, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::NotDone);
    assert!(is_unavailable(&core.signs_from(added, None), OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.send(&draft(added, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing is queued unsigned");

    // A batch that was read before the account existed and arrives now
    // does not make the lookup complete either.
    assert!(!core.set_pgp_secret_keys_of(&[], &[acct(&core, ME)]));
    assert!(is_unavailable(&core.send(&draft(added, None), Duration::ZERO), OutgoingSigning::Pgp));

    // A read in which the new account's store failed: still not settled.
    assert!(!core.set_pgp_secret_keys_of(&[], &[acct(&core, ME)]));
    assert!(is_unavailable(&core.signs_from(added, None), OutgoingSigning::Pgp));

    // The read that covers it finds its key: the first message is signed.
    let key = generate_pgp_key("New", NEW).unwrap();
    assert!(core.set_pgp_secret_keys_of(&[(acct(&core, NEW), key.secret)], &[acct(&core, ME), acct(&core, NEW)]));
    let id = core.send(&draft(added, None), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp));
    // And the first account, which has none, is known to have none.
    core.set_sign_outgoing(first, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(first, None).unwrap(), None);
}

#[test]
fn a_key_set_for_one_account_settles_that_account() {
    let (_dir, core, _first) = fixture();
    assert!(core.set_pgp_secret_keys_of(&[], &[acct(&core, ME)]));
    const NEW: &str = "new@rimu.example";
    let added = core.store().add_account(NEW, "New").unwrap();
    core.set_sign_outgoing(added, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::NotDone);
    // Generate or Import for the new account: its store is known now.
    let key = generate_pgp_key("New", NEW).unwrap();
    assert!(core.set_pgp_secret_key(acct(&core, NEW), Some(&key.secret)));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert_eq!(core.signs_from(added, None).unwrap(), Some(OutgoingSigning::Pgp));
}

// An internationalized address in a certificate.

/// An identity made of a certificate, for the addresses the certificate
/// names; it signs with a stand-in.
struct CertificateIdentity(Vec<u8>);

impl SmimeIdentity for CertificateIdentity {
    fn certificate(&self) -> &[u8] {
        &self.0
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// An identity made of a certificate and the addresses it is said to be
/// for, as one from the Keychain; it signs with a stand-in.
struct NamedIdentity {
    /// The certificate, DER.
    certificate: Vec<u8>,
    /// The addresses it reports, whatever the certificate says here.
    addresses: Vec<String>,
}

impl SmimeIdentity for NamedIdentity {
    fn certificate(&self) -> &[u8] {
        &self.certificate
    }

    fn mail_addresses(&self) -> Vec<String> {
        self.addresses.clone()
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

#[test]
fn mail_from_an_internationalized_address_its_certificate_names_is_signed() {
    const REMI: &str = "rémi@rimu.example";
    let (_dir, core, account) = fixture();
    core.store().add_sender_address(account, REMI, "Rémi").unwrap();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let utf8 = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-utf8.der").to_vec();
    let identity: SharedSmimeIdentity = Arc::new(CertificateIdentity(utf8));
    core.set_smime_identities(vec![identity]);

    assert_eq!(core.signs_from(account, Some(REMI)).unwrap(), Some(OutgoingSigning::Smime));
    let id = core.send(&draft(account, Some(REMI)), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, REMI, NOW).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    // The controls: an address no certificate names goes unsigned after
    // this complete lookup, as before.
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

// An address only the system could read.

/// The certificate of `smime-signer-ok.der` with its subject alternative
/// names made undecodable: read here, it names nobody.
fn certificate_with_unreadable_names() -> Vec<u8> {
    let mut der = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-ok.der").to_vec();
    let oid = [0x06, 0x03, 0x55, 0x1d, 0x11, 0x04];
    let at = der.windows(oid.len()).position(|window| window == oid).expect("the extension") + oid.len();
    assert_eq!(der[at + 1], 0x30);
    der[at + 1] = 0x31;
    der
}

#[test]
fn an_address_only_the_system_could_read_selects_its_identity() {
    const KNOWN: &str = "signer@rimu.example";
    let (_dir, core, account) = fixture();
    core.store().add_sender_address(account, KNOWN, "Signer").unwrap();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let certificate = certificate_with_unreadable_names();
    // Read here, the certificate names nobody: an identity that only
    // has the certificate to go by is for no address.
    core.set_smime_identities(vec![Arc::new(CertificateIdentity(certificate.clone()))]);
    assert_eq!(core.signs_from(account, Some(KNOWN)).unwrap(), None);
    // As the Keychain search hands it over: the address the system
    // recovered, and a lookup that is not complete.
    let identity: SharedSmimeIdentity = Arc::new(NamedIdentity { certificate, addresses: vec![KNOWN.to_string()] });
    core.set_smime_identities_read(vec![identity], false);

    // The known address: decided at queueing, and signed at the handoff.
    assert_eq!(core.signs_from(account, Some(KNOWN)).unwrap(), Some(OutgoingSigning::Smime));
    let id = core.send(&draft(account, Some(KNOWN)), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, KNOWN, NOW).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    assert_eq!(core.smime_certificate(KNOWN).map(|own| own.issuer), Some("Rimu Signer Test".to_string()));

    // Validity and usage still come from the certificate: after it ran out it signs nothing.
    let later = core.send(&draft(account, Some(KNOWN)), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(later).unwrap());
    let raw = core.store().outgoing_raw(later).unwrap();
    let outcome = core.sign_for_sending(later, &raw, KNOWN, 1_900_000_000).unwrap();
    assert_eq!(outcome, SignedForSending::Failed(rimu_core::SigningFailure::CertificateExpired));

    // An address nobody could read stays blocked while the lookup is incomplete.
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Smime));
    assert!(is_unavailable(&core.send(&draft(account, Some(ALIAS)), Duration::ZERO), OutgoingSigning::Smime));
}

// Comparing internationalized mailboxes.

/// An identity made of a certificate that signs with its own label, so
/// a test can tell which identity signed.
struct LabelledIdentity {
    /// The certificate, DER.
    certificate: &'static [u8],
    /// What its "signature" is.
    label: &'static str,
}

impl SmimeIdentity for LabelledIdentity {
    fn certificate(&self) -> &[u8] {
        self.certificate
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(self.label.as_bytes().to_vec())
    }
}

/// The certificate for `rémi@xn--bcher-kva.example`.
const IDN: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-idn.der");
/// The certificate for `Rémi@xn--bcher-kva.example`: another mailbox.
const IDN_UPPER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-idn-upper.der");

/// Queue a draft from an address and hand it over for signing.
///
/// Inputs: the core, the account and the address to send from. Returns
/// what the message was queued to be signed with and, when it was
/// signed, the label of the identity that signed (the stand-in
/// signature, read back from the signed message).
fn queued_and_handed_over(core: &Core, account: AccountId, from: &str) -> (Option<OutgoingSigning>, Option<String>) {
    let id = core.send(&draft(account, Some(from)), Duration::ZERO).unwrap();
    let queued = core.store().outgoing_signing(id).unwrap();
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let label = match core.sign_for_sending(id, &raw, &item.mail_from, NOW).unwrap() {
        SignedForSending::Signed(signed) => match signed_message(&signed) {
            Some(SignedMessage::Detached { signature, .. }) => Some(String::from_utf8(signature).unwrap()),
            other => panic!("not a detached signature: {other:?}"),
        },
        SignedForSending::AsItIs => None,
        SignedForSending::Failed(failure) => panic!("{failure:?}"),
    };
    (queued, label)
}

#[test]
fn a_mailbox_is_the_same_in_either_spelling_of_its_domain_and_never_in_another_case() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    // Three sending addresses, kept as typed: the domain with its own
    // letters, the domain as A-labels, and another local part.
    for alias in ["rémi@bücher.example", "rémi@xn--bcher-kva.example", "Rémi@xn--bcher-kva.example"] {
        assert!(core.store().add_sender_address(account, alias, "Rémi").unwrap(), "{alias} is an address of its own");
    }
    let kept: Vec<String> = core.store().sender_addresses(account).unwrap().into_iter().map(|a| a.email).collect();
    assert!(kept.contains(&"Rémi@xn--bcher-kva.example".to_string()), "the capital is kept: {kept:?}");

    // Only the certificate of the other mailbox: it is never selected
    // for rémi, in either spelling of the domain.
    core.set_smime_identities(vec![Arc::new(LabelledIdentity { certificate: IDN_UPPER, label: "upper" })]);
    for sender in ["rémi@bücher.example", "rémi@xn--bcher-kva.example"] {
        assert_eq!(core.signs_from(account, Some(sender)).unwrap(), None, "{sender}");
        assert_eq!(core.smime_certificate(sender), None, "{sender}");
    }
    assert_eq!(queued_and_handed_over(&core, account, "Rémi@xn--bcher-kva.example").1.as_deref(), Some("upper"));

    // Both certificates: each spelling of rémi's domain selects rémi's
    // identity, at queueing and at the handoff; Rémi selects the other.
    core.set_smime_identities(vec![
        Arc::new(LabelledIdentity { certificate: IDN_UPPER, label: "upper" }),
        Arc::new(LabelledIdentity { certificate: IDN, label: "lower" }),
    ]);
    for sender in ["rémi@bücher.example", "rémi@xn--bcher-kva.example"] {
        let (queued, signer) = queued_and_handed_over(&core, account, sender);
        assert_eq!(queued, Some(OutgoingSigning::Smime), "{sender}");
        assert_eq!(signer.as_deref(), Some("lower"), "{sender}");
        assert!(core.smime_certificate(sender).is_some(), "{sender}: shown in Settings");
    }
    assert_eq!(queued_and_handed_over(&core, account, "Rémi@xn--bcher-kva.example").1.as_deref(), Some("upper"));

    // An ASCII address is still compared without case.
    core.set_smime_identities(vec![certificate()]);
    assert_eq!(core.signs_from(account, Some("Reader@Rimu.Example")).unwrap(), Some(OutgoingSigning::Smime));
}

// The key of an account that was removed.

/// A second account whose address the first also sends from, with a PGP
/// key of its own; the first account signs with PGP and has no key.
///
/// Returns the core's directory guard, the core, the first account and
/// the second.
fn two_accounts_sharing_an_address() -> (tempfile::TempDir, Core, AccountId, AccountId) {
    let (dir, core, first) = fixture();
    let second = core.store().add_account(ALIAS, "Billing").unwrap();
    let key = generate_pgp_key("Billing", ALIAS).unwrap();
    assert!(core.set_pgp_secret_keys_of(&[(acct(&core, ALIAS), key.secret)], &[acct(&core, ME), acct(&core, ALIAS)]));
    core.set_sign_outgoing(first, Some(OutgoingSigning::Pgp)).unwrap();
    (dir, core, first, second)
}

/// Hand a queued message over for signing.
///
/// Inputs: the core and the outbox id. Returns what became of it.
fn handed_over(core: &Core, id: OutboxId) -> SignedForSending {
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    core.sign_for_sending(id, &raw, &item.mail_from, now()).unwrap()
}

#[test]
fn the_key_of_a_removed_account_signs_nothing() {
    // While both accounts are here, the other account's key signs for the alias.
    let (_dir, core, first, second) = two_accounts_sharing_an_address();
    assert_eq!(core.signs_from(first, Some(ALIAS)).unwrap(), Some(OutgoingSigning::Pgp));
    let before = core.send(&draft(first, Some(ALIAS)), Duration::ZERO).unwrap();
    assert!(
        matches!(handed_over(&core, before), SignedForSending::Signed(_)),
        "fallback between accounts that are here"
    );

    // Removed between queueing and the handoff: the message that was to
    // be signed is not signed with the removed account's key, and is not
    // sent unsigned.
    let waiting = core.send(&draft(first, Some(ALIAS)), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(waiting).unwrap(), Some(OutgoingSigning::Pgp));
    core.remove_account(second).unwrap();
    let raw = core.store().outgoing_raw(waiting).unwrap();
    assert_eq!(handed_over(&core, waiting), SignedForSending::Failed(rimu_core::SigningFailure::NoKey));
    assert_eq!(core.store().outgoing_signing(waiting).unwrap(), Some(OutgoingSigning::Pgp), "still to be signed");
    assert_eq!(core.store().outgoing_raw(waiting).unwrap(), raw, "and unchanged");

    // Removed before queueing: no key names the alias any more, which is
    // settled (every account there is was read), so it goes unsigned as
    // any address without a key does.
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert_eq!(core.signs_from(first, Some(ALIAS)).unwrap(), None);
    assert_eq!(core.pgp_secret_key(second), None, "the core no longer holds it");
}

#[test]
fn a_key_whose_account_is_gone_from_the_store_is_not_offered() {
    // The account's rows go without the core being told (another tool on
    // the same data): the key it still holds is not used.
    let (_dir, core, first, second) = two_accounts_sharing_an_address();
    let waiting = core.send(&draft(first, Some(ALIAS)), Duration::ZERO).unwrap();
    core.store().remove_account(second).unwrap();
    assert_eq!(core.signs_from(first, Some(ALIAS)).unwrap(), None);
    assert_eq!(handed_over(&core, waiting), SignedForSending::Failed(rimu_core::SigningFailure::NoKey));
}

// Repairing a key that was rejected.

#[test]
fn repairing_a_rejected_key_completes_the_lookup_again() {
    for repair_with_a_key in [true, false] {
        let (_dir, core, account) = fixture();
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        assert!(!core.set_pgp_secret_keys_of(&[(acct(&core, ME), b"not a key".to_vec())], &[acct(&core, ME)]));
        assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
        assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Pgp));

        if repair_with_a_key {
            // Import or Generate puts a key that can be read in its place.
            let key = generate_pgp_key("Reader", ME).unwrap();
            assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
            assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp));
        } else {
            // Remove takes the account's key away.
            assert!(!core.set_pgp_secret_key(acct(&core, ME), None));
            assert_eq!(core.signs_from(account, None).unwrap(), None);
        }
        // Every store has been read now: an address no key names follows
        // the usual rule and goes unsigned.
        assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete, "repaired with a key: {repair_with_a_key}");
        assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
    }
}

#[test]
fn a_repair_does_not_settle_another_account_that_is_still_unread() {
    const OTHER: &str = "other@rimu.example";
    for other_was_rejected in [true, false] {
        let (_dir, core, account) = fixture();
        core.store().add_account(OTHER, "Other").unwrap();
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let junk = b"not a key".to_vec();
        if other_was_rejected {
            // Both accounts' stores were read; both hold bytes that are not a key.
            let stored = [(acct(&core, ME), junk.clone()), (acct(&core, OTHER), junk)];
            assert!(!core.set_pgp_secret_keys_of(&stored, &[acct(&core, ME), acct(&core, OTHER)]));
        } else {
            // The other account's store could not be read at all.
            assert!(!core.set_pgp_secret_keys_of(&[(acct(&core, ME), junk)], &[acct(&core, ME)]));
        }
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
        assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp), "its own address signs");
        assert_ne!(core.pgp_keys_lookup(), CredentialLookup::Complete, "the other account is not settled");
        assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Pgp));
    }
}

// The sender shown at Send.

/// A message is queued from the sender its editor showed or not at all:
/// a new default address, a removed alias and signing turned off each
/// leave the Outbox and the saved draft as they were, for Send and Send
/// Later. No mark shown asks for nothing.
#[test]
fn a_message_is_queued_only_from_the_sender_shown() {
    let (_dir, core, account) = fixture();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_keys(&[(account, key.secret.to_vec())], true));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let shown = |email: &str, signing| ExpectedSender { email: email.into(), signing };
    let signed = shown(ME, Some(OutgoingSigning::Pgp));
    let undo = Duration::from_secs(600);
    let queued = || core.store().waiting_outgoing().unwrap().len();
    let refused = |draft: &Draft, expected: &ExpectedSender| {
        let before = queued();
        for later in [false, true] {
            let answer = if later {
                core.send_at_as_shown(draft, None, NOW + 600, NOW, Some(expected), &[])
            } else {
                core.send_as_shown(draft, undo, None, Some(expected), &[])
            };
            assert!(matches!(answer, Err(CoreError::SenderChanged)), "later: {later}, {answer:?}");
        }
        assert_eq!(queued(), before);
    };

    core.send_as_shown(&draft(account, None), undo, None, Some(&signed), &[]).unwrap();
    core.send_at_as_shown(&draft(account, None), None, NOW + 600, NOW, Some(&signed), &[]).unwrap();
    assert_eq!(queued(), 2);

    // Another default address, which has no key.
    core.store().set_default_sender(account, ALIAS).unwrap();
    refused(&draft(account, None), &signed);
    // Also when the keys of all accounts are not read, so that it is not
    // known how the new address signs: the address is compared first.
    assert!(!core.set_pgp_secret_keys(&[(account, key.secret.to_vec())], false));
    assert!(matches!(core.signs_from(account, None), Err(CoreError::SigningUnavailable(_))));
    refused(&draft(account, None), &signed);
    assert!(core.set_pgp_secret_keys(&[(account, key.secret.to_vec())], true));
    core.send_as_shown(&draft(account, None), undo, None, Some(&shown(ALIAS, None)), &[]).unwrap();
    // The address chosen by hand does not follow the default.
    core.send_as_shown(&draft(account, Some(ME)), undo, None, Some(&signed), &[]).unwrap();

    // The alias chosen by hand is removed: the main address does not stand in for it.
    core.store().remove_sender_address(account, ALIAS).unwrap();
    refused(&draft(account, Some(ALIAS)), &shown(ALIAS, None));

    // Signing turned off after the mark was shown.
    core.set_sign_outgoing(account, None).unwrap();
    refused(&draft(account, None), &signed);
    core.send_as_shown(&draft(account, None), undo, None, Some(&shown(ME, None)), &[]).unwrap();
}
