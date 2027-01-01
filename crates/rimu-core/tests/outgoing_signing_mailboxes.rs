//! Signing outgoing mail, mailboxes: an address is matched as a
//! mailbox wherever a sender is chosen (a draft's From, Reply, Reply All,
//! Forward, a draft taken over from the server), and what is matched is
//! the address as the account has it stored; OpenPGP keys belong to
//! accounts by id, so two accounts whose addresses differ only in case
//! never share a key, a "was read" or a failure.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, CoreError, CredentialLookup, Draft, OutgoingSigning, SignedForSending, SigningFailure,
};
use rimu_crypto::{KeyWrap, SmimeIdentity};
use rimu_mime::{no_extract, parse_message, signed_message, SignedMessage};
use rimu_model::Address;
use rimu_store::{AccountId, Flags, Location, MailboxRole, OutboxId};
use zeroize::Zeroizing;

/// The account's own address.
const ME: &str = "reader@rimu.example";
/// The mailbox of the first certificate, its domain as A-labels.
const LOWER: &str = "rémi@xn--bcher-kva.example";
/// The same mailbox, its domain in its own letters.
const LOWER_UNICODE: &str = "rémi@bücher.example";
/// Another mailbox: a capital in a local part outside ASCII.
const UPPER: &str = "Rémi@xn--bcher-kva.example";
/// That other mailbox, its domain in its own letters.
const UPPER_UNICODE: &str = "Rémi@bücher.example";
/// The time signatures are made at: inside the certificates' validity.
const NOW: i64 = 1_800_000_000;

/// The certificate for [`LOWER`].
const IDN: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-idn.der");
/// The certificate for [`UPPER`].
const IDN_UPPER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-idn-upper.der");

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

/// A core with one account that signs with S/MIME and holds both
/// certificates, and the given sending addresses beside its own.
///
/// Input: the aliases to add. Returns the directory guard, the core and
/// the account.
fn fixture(aliases: &[&str]) -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    for alias in aliases {
        assert!(core.store().add_sender_address(account, alias, "Rémi").unwrap());
    }
    assert!(core.set_pgp_secret_keys(&[], true));
    core.set_smime_identities(vec![
        Arc::new(LabelledIdentity { certificate: IDN_UPPER, label: "upper" }),
        Arc::new(LabelledIdentity { certificate: IDN, label: "lower" }),
    ]);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    (dir, core, account)
}

/// A draft to Anna.
///
/// Inputs: the account and the address to send from, if one is chosen.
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

/// What became of a draft that was queued and handed over for signing.
#[derive(Debug, PartialEq, Eq)]
struct Sent {
    /// The envelope sender.
    mail_from: String,
    /// The address in the From header.
    header_from: String,
    /// What it was queued to be signed with.
    queued: Option<OutgoingSigning>,
    /// The label of the identity that signed; `None` when it went unsigned.
    signer: Option<String>,
}

impl Sent {
    /// What a message from a mailbox signed by an identity looks like.
    ///
    /// Inputs: the stored address it goes out from and the identity's label.
    fn signed_from(address: &str, label: &str) -> Self {
        Self {
            mail_from: address.into(),
            header_from: address.into(),
            queued: Some(OutgoingSigning::Smime),
            signer: Some(label.into()),
        }
    }
}

/// Queue a draft and hand it over for signing.
///
/// Inputs: the core and the draft. Returns the envelope sender, the From
/// header, the queued requirement and who signed.
fn send(core: &Core, draft: &Draft) -> Sent {
    let id = core.send(draft, Duration::ZERO).unwrap();
    let queued = core.store().outgoing_signing(id).unwrap();
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let header_from =
        parse_message(&raw, &no_extract).unwrap().from.first().and_then(|from| from.email.clone()).unwrap_or_default();
    let signer = match core.sign_for_sending(id, &raw, &item.mail_from, NOW).unwrap() {
        SignedForSending::Signed(signed) => match signed_message(&signed) {
            Some(SignedMessage::Detached { signature, .. }) => Some(String::from_utf8(signature).unwrap()),
            other => panic!("not a detached signature: {other:?}"),
        },
        SignedForSending::AsItIs => None,
        SignedForSending::Failed(failure) => panic!("{failure:?}"),
    };
    Sent { mail_from: item.mail_from, header_from, queued, signer }
}

// A sender asked for in another spelling of its domain.

#[test]
fn a_sender_asked_for_in_the_other_spelling_of_its_domain_is_the_stored_alias() {
    // The alias stored one way, the draft asks the other way; then the reverse.
    for (stored, asked, label) in [
        (LOWER_UNICODE, LOWER, "lower"),
        (LOWER, LOWER_UNICODE, "lower"),
        (UPPER, UPPER_UNICODE, "upper"),
        (UPPER_UNICODE, UPPER, "upper"),
    ] {
        let (_dir, core, account) = fixture(&[stored]);
        assert_eq!(core.store().sender_for(account, Some(asked)).unwrap().email, stored, "{stored} asked as {asked}");
        assert_eq!(core.signs_from(account, Some(asked)).unwrap(), Some(OutgoingSigning::Smime));
        assert_eq!(send(&core, &draft(account, Some(asked))), Sent::signed_from(stored, label), "{stored} as {asked}");
    }
    // The other mailbox is not this alias: the default sends, which has no certificate.
    let (_dir, core, account) = fixture(&[UPPER]);
    let sent = send(&core, &draft(account, Some(LOWER_UNICODE)));
    assert_eq!((sent.mail_from.as_str(), sent.queued, sent.signer), (ME, None, None));
}

#[test]
fn one_mailbox_is_one_alias_in_either_spelling() {
    let (_dir, core, account) = fixture(&[LOWER_UNICODE]);
    let aliases = |core: &Core| -> Vec<String> {
        let all = core.store().sender_addresses(account).unwrap();
        all.into_iter().filter(|address| !address.is_main).map(|address| address.email).collect()
    };
    // Added again the other way: the same alias, renamed, spelled as it was.
    assert!(core.store().add_sender_address(account, LOWER, "Rémi B.").unwrap());
    assert_eq!(aliases(&core), [LOWER_UNICODE]);
    assert_eq!(core.store().sender_for(account, Some(LOWER)).unwrap().display_name, "Rémi B.");
    // The other mailbox is another alias.
    assert!(core.store().add_sender_address(account, UPPER, "Rémi").unwrap());
    assert_eq!(aliases(&core), [UPPER, LOWER_UNICODE]);
    // Default and removal find the alias by either spelling.
    core.store().set_default_sender(account, LOWER).unwrap();
    assert_eq!(core.store().sender_for(account, None).unwrap().email, LOWER_UNICODE);
    assert!(core.store().remove_sender_address(account, LOWER).unwrap().is_some());
    assert_eq!(aliases(&core), [UPPER]);
    assert_eq!(core.store().sender_for(account, None).unwrap().email, ME, "the default fell back");
}

// Reply, Reply All, Forward and a draft taken over from the server.

/// A message from Anna to an address, with Bob in Cc.
///
/// Input: the recipient as the header has it. Returns the raw message.
fn message_to(recipient: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}@studio.example>\r\nFrom: Anna <anna@studio.example>\r\nTo: {recipient}\r\n\
         Cc: bob@studio.example\r\nSubject: Invoice\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\
         MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nPlease check the invoice.\r\n",
        id = recipient.len()
    )
    .into_bytes()
}

/// A draft written in another mail client, from an address.
///
/// Input: the sender as the header has it. Returns the raw message.
fn server_draft_from(sender: &str) -> Vec<u8> {
    format!(
        "Message-ID: <draft@elsewhere.example>\r\nFrom: {sender}\r\nTo: anna@studio.example\r\n\
         Subject: Invoice\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
         Content-Type: text/plain; charset=utf-8\r\n\r\nThe invoice looks right.\r\n"
    )
    .into_bytes()
}

/// The four ways a draft gets its sender from a stored message.
#[derive(Debug, Clone, Copy)]
enum Way {
    /// Reply.
    Reply,
    /// Reply All.
    ReplyAll,
    /// Forward.
    Forward,
    /// Editing a draft that another client left in Drafts.
    AdoptedDraft,
}

/// Every way, for a test to go through.
const WAYS: [Way; 4] = [Way::Reply, Way::ReplyAll, Way::Forward, Way::AdoptedDraft];

/// Make the draft a way gives for a message about an address.
///
/// Inputs: the core, the account, the way, the address as the stored
/// message has it (its recipient, or the sender of the server's draft)
/// and the IMAP uid to store the message under. Returns the draft with
/// a recipient, ready to send.
fn draft_by(core: &Core, account: AccountId, way: Way, address: &str, uid: u32) -> Draft {
    let role = match way {
        Way::Reply | Way::ReplyAll | Way::Forward => MailboxRole::Inbox,
        Way::AdoptedDraft => MailboxRole::Drafts,
    };
    let name = match role {
        MailboxRole::Drafts => "Drafts",
        _ => "INBOX",
    };
    let mailbox = core.store().upsert_mailbox(account, name, Some(role)).unwrap();
    let raw = match way {
        Way::Reply | Way::ReplyAll | Way::Forward => message_to(address),
        Way::AdoptedDraft => server_draft_from(address),
    };
    let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, &raw).unwrap().doc_id;
    let anna = vec![Address { name: None, email: Some("anna@studio.example".into()) }];
    match way {
        Way::Reply => core.reply_draft(doc, false).unwrap(),
        Way::ReplyAll => core.reply_draft(doc, true).unwrap(),
        Way::Forward => Draft { to: anna, ..core.forward_draft(doc).unwrap() },
        Way::AdoptedDraft => {
            let id = core.edit_draft_message(doc).unwrap().expect("a draft in Drafts");
            let content = core.store().draft(id).unwrap();
            Draft { from: content.from, ..draft(account, None) }
        }
    }
}

#[test]
fn a_draft_made_from_a_message_sends_from_the_alias_it_was_addressed_to() {
    // The alias with the capital alone, then both aliases: the message's
    // address picks its own mailbox, as stored, in either spelling of
    // the domain, and that mailbox's certificate signs.
    for aliases in [&[UPPER][..], &[UPPER, LOWER][..], &[LOWER, UPPER][..]] {
        for (index, way) in WAYS.into_iter().enumerate() {
            for (spelling, written) in [UPPER, UPPER_UNICODE].into_iter().enumerate() {
                let (_dir, core, account) = fixture(aliases);
                let uid = u32::try_from(index * 2 + spelling + 1).unwrap();
                let made = draft_by(&core, account, way, written, uid);
                assert_eq!(made.from.as_deref(), Some(UPPER), "{way:?} of mail for {written}, aliases {aliases:?}");
                assert_eq!(send(&core, &made), Sent::signed_from(UPPER, "upper"), "{way:?} for {written}");
            }
        }
    }
    // With both, mail for the other mailbox picks the other alias.
    for way in WAYS {
        let (_dir, core, account) = fixture(&[UPPER, LOWER]);
        let made = draft_by(&core, account, way, LOWER_UNICODE, 1);
        assert_eq!(made.from.as_deref(), Some(LOWER), "{way:?}");
        assert_eq!(send(&core, &made), Sent::signed_from(LOWER, "lower"), "{way:?}");
    }
    // Mail for a mailbox the account does not have: the default, unsigned.
    for way in WAYS {
        let (_dir, core, account) = fixture(&[UPPER]);
        let made = draft_by(&core, account, way, LOWER, 1);
        assert_eq!(made.from, None, "{way:?}: rémi is not Rémi");
        let sent = send(&core, &made);
        assert_eq!((sent.mail_from.as_str(), sent.queued, sent.signer), (ME, None, None), "{way:?}");
    }
}

#[test]
fn a_reply_to_all_leaves_out_the_users_own_mailbox_in_either_spelling() {
    let (_dir, core, account) = fixture(&[UPPER]);
    let made = draft_by(&core, account, Way::ReplyAll, UPPER_UNICODE, 1);
    let everyone: Vec<String> = made.to.iter().chain(&made.cc).filter_map(|address| address.email.clone()).collect();
    assert_eq!(everyone, ["anna@studio.example", "bob@studio.example"]);
}

// OpenPGP keys belong to accounts by id.

/// Two accounts whose addresses differ only in the case of a letter
/// outside ASCII; both sign with PGP.
///
/// Returns the directory guard, the core, the account with the small
/// letter and the one with the capital.
fn two_accounts_apart_by_case() -> (tempfile::TempDir, Core, AccountId, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let lower = core.store().add_account("rémi@domain.test", "Rémi").unwrap();
    let upper = core.store().add_account("Rémi@domain.test", "Rémi").unwrap();
    assert_ne!(lower, upper, "two accounts");
    core.set_smime_identities(Vec::new());
    for account in [lower, upper] {
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    }
    (dir, core, lower, upper)
}

/// Whether sending is refused because the keys are not all read.
///
/// Input: the answer to queueing or to "will it be signed".
fn is_unavailable<T: std::fmt::Debug>(answer: &Result<T, CoreError>) -> bool {
    matches!(answer, Err(CoreError::SigningUnavailable(OutgoingSigning::Pgp)))
}

/// Whether nothing of an account is in the Outbox.
///
/// Inputs: the core and the account.
fn nothing_queued(core: &Core, account: AccountId) -> bool {
    core.store().outbox(account).unwrap().is_empty()
}

/// The time now, Unix seconds: what a PGP signature is made at. Read
/// after the test's keys were generated, so a key made a moment ago
/// exists at the time it signs (the fixed [`NOW`] is for the
/// certificate fixtures, whose validity is fixed).
fn clock() -> i64 {
    let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap();
    i64::try_from(since.as_secs()).unwrap()
}

/// Hand a queued message over for signing with a PGP key, now.
///
/// Inputs: the core and the outbox id. Returns what became of it.
fn handed_over(core: &Core, id: OutboxId) -> SignedForSending {
    let item = core.store().outgoing(id).unwrap().unwrap();
    // Claimed once; a message handed over a second time is claimed already.
    core.store().claim_outgoing(id).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();
    core.sign_for_sending(id, &raw, &item.mail_from, clock()).unwrap()
}

#[test]
fn one_accounts_read_does_not_stand_for_an_account_that_differs_in_case() {
    let (_dir, core, lower, upper) = two_accounts_apart_by_case();
    // The first account's key names an address of its own that is no
    // spelling of the second account's (PGP user ids are still compared
    // without case, so a key for rémi@ would name Rémi@ too).
    core.store().add_sender_address(lower, "remi@domain.test", "Rémi").unwrap();
    let key = generate_pgp_key("Rémi", "remi@domain.test").unwrap();

    // Before the second account's store is read: only the first is named.
    assert!(!core.set_pgp_secret_keys_of(&[(lower, key.secret.clone())], &[lower]));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::NotDone);
    assert!(is_unavailable(&core.signs_from(upper, None)));
    assert!(is_unavailable(&core.send(&draft(upper, None), Duration::ZERO)));
    assert!(nothing_queued(&core, upper), "nothing unsigned was queued");
    assert_eq!(core.pgp_secret_key(upper), None, "the other account's key is not this one's");
    assert!(core.pgp_secret_key(lower).is_some());

    // Its stored bytes were read and are not a key: failed, for that account.
    assert!(
        !core.set_pgp_secret_keys_of(&[(lower, key.secret.clone()), (upper, b"not a key".to_vec())], &[lower, upper])
    );
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    assert!(is_unavailable(&core.send(&draft(upper, None), Duration::ZERO)));
    assert!(nothing_queued(&core, upper));
    assert!(core.pgp_secret_key(lower).is_some(), "the first account's key is untouched");

    // Repaired: the second account's key is taken away, both are settled.
    assert!(!core.set_pgp_secret_key(upper, None));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert!(core.pgp_secret_key(lower).is_some());
}

#[test]
fn removing_one_of_two_accounts_that_differ_in_case_leaves_the_other_whole() {
    for remove_the_lower in [true, false] {
        let (_dir, core, lower, upper) = two_accounts_apart_by_case();
        let lower_key = generate_pgp_key("Rémi", "rémi@domain.test").unwrap();
        let upper_key = generate_pgp_key("Rémi", "Rémi@domain.test").unwrap();
        let stored = [(lower, lower_key.secret.clone()), (upper, upper_key.secret.clone())];
        assert!(core.set_pgp_secret_keys_of(&stored, &[lower, upper]));
        let (gone, survivor, survivors_key) =
            if remove_the_lower { (lower, upper, &upper_key) } else { (upper, lower, &lower_key) };
        core.remove_account(gone).unwrap();
        assert_eq!(core.pgp_secret_key(survivor).map(|key| key.key_id), Some(survivors_key.key_id.clone()));
        assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete, "the survivor is still read");
        assert_eq!(core.pgp_secret_key(gone), None);
        // The survivor's mail is signed with its own key.
        let id = core.send(&draft(survivor, None), Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp));
        assert!(matches!(handed_over(&core, id), SignedForSending::Signed(_)));
    }
}

#[test]
fn a_key_of_another_account_that_is_here_still_signs_for_an_alias() {
    // Fallback between accounts that are here is kept: the first account
    // sends from an address only the second account's key names.
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let first = core.store().add_account(ME, "Reader").unwrap();
    let second = core.store().add_account("billing@rimu.example", "Billing").unwrap();
    core.store().add_sender_address(first, "billing@rimu.example", "Billing").unwrap();
    core.set_smime_identities(Vec::new());
    core.set_sign_outgoing(first, Some(OutgoingSigning::Pgp)).unwrap();
    let key = generate_pgp_key("Billing", "billing@rimu.example").unwrap();
    assert!(core.set_pgp_secret_keys_of(&[(second, key.secret)], &[first, second]));
    let id = core.send(&draft(first, Some("billing@rimu.example")), Duration::ZERO).unwrap();
    assert!(matches!(handed_over(&core, id), SignedForSending::Signed(_)));
}

// A key signs for the mailbox its user id names.

#[test]
fn a_key_for_a_mailbox_that_differs_in_case_does_not_sign_for_the_other() {
    let (_dir, core, lower, upper) = two_accounts_apart_by_case();
    // The first account's key names that account's own address.
    let lower_key = generate_pgp_key("Rémi", "rémi@domain.test").unwrap();
    let upper_key = generate_pgp_key("Rémi", "Rémi@domain.test").unwrap();

    // A message of the second account, queued to be signed while it had its key.
    let both = [(lower, lower_key.secret.clone()), (upper, upper_key.secret.clone())];
    assert!(core.set_pgp_secret_keys_of(&both, &[lower, upper]));
    let waiting = core.send(&draft(upper, None), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(waiting).unwrap(), Some(OutgoingSigning::Pgp));
    let raw = core.store().outgoing_raw(waiting).unwrap();

    // Only the first account's store is read now. Its key does not name
    // Rémi@: the second account's sender is blocked, nothing is queued,
    // and the waiting message is put off, not signed with that key.
    assert!(!core.set_pgp_secret_keys_of(&[(lower, lower_key.secret.clone())], &[lower]));
    assert!(is_unavailable(&core.signs_from(upper, None)));
    assert!(is_unavailable(&core.send(&draft(upper, None), Duration::ZERO)));
    assert_eq!(core.store().outbox(upper).unwrap().len(), 1, "nothing new was queued");
    assert_eq!(handed_over(&core, waiting), SignedForSending::Failed(SigningFailure::KeysNotRead));
    assert_eq!(core.store().outgoing_raw(waiting).unwrap(), raw, "unchanged");
    // The first account's own mail is signed as ever.
    assert_eq!(core.signs_from(lower, None).unwrap(), Some(OutgoingSigning::Pgp));

    // Read in full, the second account has no key: its mail goes
    // unsigned, and what was queued to be signed is not sent.
    assert!(core.set_pgp_secret_keys_of(&[(lower, lower_key.secret)], &[lower, upper]));
    assert_eq!(core.signs_from(upper, None).unwrap(), None);
    assert_eq!(handed_over(&core, waiting), SignedForSending::Failed(SigningFailure::NoKey));
}

#[test]
fn another_accounts_key_signs_for_an_alias_only_when_it_names_that_very_mailbox() {
    let (_dir, core, lower, upper) = two_accounts_apart_by_case();
    let first = core.store().add_account(ME, "Reader").unwrap();
    core.store().add_sender_address(first, "Rémi@domain.test", "Rémi").unwrap();
    core.set_sign_outgoing(first, Some(OutgoingSigning::Pgp)).unwrap();
    let lower_key = generate_pgp_key("Rémi", "rémi@domain.test").unwrap();
    let upper_key = generate_pgp_key("Rémi", "Rémi@domain.test").unwrap();
    let upper_secret = upper_key.secret.clone();
    let everyone = [first, lower, upper];

    // Only the key for rémi@ is there: it does not name the alias Rémi@.
    assert!(core.set_pgp_secret_keys_of(&[(lower, lower_key.secret.clone())], &everyone));
    assert_eq!(core.signs_from(first, Some("Rémi@domain.test")).unwrap(), None);

    // The key that names Rémi@ signs for the alias, from the other account.
    assert!(core.set_pgp_secret_keys_of(&[(lower, lower_key.secret), (upper, upper_secret)], &everyone));
    let id = core.send(&draft(first, Some("Rémi@domain.test")), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp));
    let SignedForSending::Signed(signed) = handed_over(&core, id) else { panic!("not signed") };
    let Some(SignedMessage::Detached { signature, .. }) = signed_message(&signed) else { panic!("not detached") };
    let made_by = rimu_crypto::pgp_signature_issuers(&signature);
    let uppers = rimu_crypto::PgpKey::from_bytes(upper_key.public_armored.as_bytes()).unwrap().key_ids();
    assert!(!made_by.is_empty() && made_by.iter().all(|id| uppers.contains(id)), "the key that names the mailbox");
}

// A hidden recipient that differs from a named one in case.

/// The draft a queued message turns back into, as a draft to send again.
///
/// Inputs: the core and the saved draft's id.
fn as_draft(core: &Core, id: rimu_store::DraftId) -> Draft {
    let content = core.store().draft(id).unwrap();
    let addresses = |list: &[String]| {
        list.iter().map(|email| Address { name: None, email: Some(email.clone()) }).collect::<Vec<_>>()
    };
    Draft {
        account: content.account,
        from: content.from.clone(),
        to: addresses(&content.to),
        cc: addresses(&content.cc),
        bcc: addresses(&content.bcc),
        subject: content.subject.clone(),
        markdown: content.markdown.clone(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

#[test]
fn a_bcc_recipient_that_differs_from_to_only_in_case_survives_editing() {
    const SHOWN: &str = "Rémi@example.test";
    const HIDDEN: &str = "rémi@example.test";
    let (_dir, core, account) = fixture(&[]);
    core.set_sign_outgoing(account, None).unwrap();
    let mut first = draft(account, None);
    first.to = vec![Address { name: None, email: Some(SHOWN.into()) }];
    first.bcc = vec![Address { name: None, email: Some(HIDDEN.into()) }];

    let check = |id: OutboxId| {
        let item = core.store().outgoing(id).unwrap().unwrap();
        assert_eq!(item.rcpt_to, [SHOWN, HIDDEN], "the envelope has both");
        let view = core.outgoing_view(id).unwrap().unwrap();
        assert_eq!(view.bcc, [HIDDEN], "the Outbox shows the hidden recipient");
        let raw = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
        let headers = raw.split("\r\n\r\n").next().unwrap();
        assert!(!headers.to_lowercase().contains("bcc:"), "no Bcc header");
        assert!(headers.contains(SHOWN) && !headers.contains(HIDDEN), "only the To address is in the headers");
    };
    let queued = core.send(&first, Duration::from_secs(600)).unwrap();
    check(queued);

    // Edit: the draft it turns into has the hidden recipient, and so has
    // the message queued from it again (Undo of Cancel goes the same way).
    let saved = core.outgoing_to_draft(queued).unwrap().expect("back to a draft");
    assert_eq!(core.store().draft(saved).unwrap().bcc, [HIDDEN]);
    let again = core.send_cancelled_again(saved, Duration::from_secs(600)).unwrap();
    check(again);
    let saved = core.outgoing_to_draft(again).unwrap().expect("back to a draft");
    let third = core.send_replacing(&as_draft(&core, saved), Duration::from_secs(600), Some(saved)).unwrap();
    check(third);
}

// The default sender's name outlives the merge of its
// alias into the account's own address.

#[test]
fn a_default_alias_merged_into_the_own_address_keeps_its_name_in_from() {
    // (the alias's name, whether it is the default, the name in From afterwards)
    for (alias_name, is_default, name_after) in [
        ("Rémi P", true, Some("Rémi P")),
        // Sent without a name before, and after.
        ("", true, None),
        // Not the default: mail went out under the account's name, and still does.
        ("Rémi P", false, Some("Rémi")),
        ("", false, Some("Rémi")),
    ] {
        merged_alias_case(alias_name, is_default, name_after);
    }
}

/// One case of [`a_default_alias_merged_into_the_own_address_keeps_its_name_in_from`].
///
/// Inputs: the alias's display name, whether it is the account's default
/// and the display name expected in the From header of mail queued after
/// the store was opened again (`None` for a bare address).
fn merged_alias_case(alias_name: &str, is_default: bool, name_after: Option<&str>) {
    const UNICODE: &str = "rémi@bücher.example";
    const PUNYCODE: &str = "rémi@xn--bcher-kva.example";
    let dir = tempfile::tempdir().unwrap();
    let account = {
        let core = Core::open(dir.path()).unwrap();
        core.store().add_account(UNICODE, "Rémi").unwrap()
    };
    // As an older version could store it: the own address spelled the
    // other way as an alias, named differently, and the default.
    let db = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    db.execute(
        "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)",
        rusqlite::params![account.0, PUNYCODE, alias_name],
    )
    .unwrap();
    let default = is_default.then_some(PUNYCODE);
    db.execute("UPDATE account SET default_from = ?2 WHERE id = ?1", rusqlite::params![account.0, default]).unwrap();
    drop(db);

    let core = Core::open(dir.path()).unwrap();
    assert!(core.set_pgp_secret_keys(&[], true));
    core.set_smime_identities(Vec::new());
    let sender = core.store().sender_for(account, None).unwrap();
    assert_eq!((sender.email.as_str(), sender.is_main), (UNICODE, true));
    assert_eq!(sender.display_name, name_after.unwrap_or_default());

    let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();
    let from = parse_message(&raw, &no_extract).unwrap().from;
    assert_eq!(from.len(), 1);
    assert_eq!(from[0].name.as_deref(), name_after, "alias {alias_name:?}, default {is_default}");
    let raw = String::from_utf8_lossy(&raw).into_owned();
    let header = raw.lines().find(|line| line.starts_with("From:")).unwrap();
    // Without a name the field is the address alone, bare or in angle brackets.
    let value = header.trim_start_matches("From:").trim();
    let has_name = !(value.starts_with('<') || !value.contains('<'));
    assert_eq!(has_name, name_after.is_some(), "no name where none was sent before: {header}");
    assert_eq!(from[0].email.as_deref().map(rimu_model::mailbox_key), Some(rimu_model::mailbox_key(UNICODE)));
}
