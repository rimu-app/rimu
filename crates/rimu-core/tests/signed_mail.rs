//! End-to-end tests for signed mail: store the sample messages of
//! `rimu-crypto` the way sync does and ask what their signatures say.

use base64::Engine;
use rimu_core::{Core, SigningStatus, PgpKeyOrigin};
use rimu_model::DocId;
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

const PGP_SIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-signed.eml");
const PGP_AUTOCRYPT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-autocrypt.eml");
const PGP_OTHER_ADDRESS: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-other-address.eml");
const BILLING_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-billing.key");
const SMIME_ROOT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-ca.der");
const SMIME_SIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signed.eml");
const SMIME_OPAQUE: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque.eml");
const SMIME_OTHER_ADDRESS: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-other-address.eml");
const SMIME_EXPIRED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-expired.eml");

/// Gmail's word that a message came from petrova.example.
const VOUCHED: &str = "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@petrova.example;\r\n       \
     dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=petrova.example\r\n";

/// Put header lines in front of a message.
///
/// Inputs: complete header lines and the raw message. Returns the new
/// message; nothing a signature covers changes.
fn with_headers(headers: &str, raw: &[u8]) -> Vec<u8> {
    [headers.as_bytes(), raw].concat()
}

/// Replace text in a raw message.
///
/// Inputs: the message, the text to find (present exactly once) and its
/// replacement. Returns the changed message.
fn replaced(raw: &[u8], from: &str, to: &str) -> Vec<u8> {
    let text = String::from_utf8(raw.to_vec()).unwrap();
    assert_eq!(text.matches(from).count(), 1, "{from:?}");
    text.replace(from, to).into_bytes()
}

/// A Gmail account with an Inbox and Junk.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The Inbox.
    inbox: MailboxId,
    /// The Junk mailbox.
    junk: MailboxId,
    /// The next UID to hand out.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with the account and its mailboxes. Returns the fixture.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let junk = core.store().upsert_mailbox(account, "[Gmail]/Spam", Some(MailboxRole::Junk)).unwrap();
        Self { _dir: dir, core, inbox, junk, next_uid: 1 }
    }

    /// Store a message in a mailbox the way sync does. Returns its id.
    fn store(&mut self, mailbox: MailboxId, raw: &[u8]) -> DocId {
        let location = Location { mailbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }

    /// Store a message in the Inbox. Returns its id.
    fn inbox(&mut self, raw: &[u8]) -> DocId {
        let inbox = self.inbox;
        self.store(inbox, raw)
    }

    /// What the signature of a message says, with the samples' own S/MIME
    /// root trusted.
    fn signature(&self, doc: DocId) -> Option<SigningStatus> {
        self.core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap()
    }
}

#[test]
fn unsigned_mail_has_no_signature() {
    let mut f = Fixture::new();
    let doc = f.inbox(b"From: a@b.example\r\nSubject: hi\r\n\r\nhello\r\n");
    assert_eq!(f.core.signing_status(doc).unwrap(), None);
}

#[test]
fn a_pgp_signature_holds_with_the_key_the_vouched_for_sender_announced() {
    let mut f = Fixture::new();
    let doc = f.inbox(&with_headers(VOUCHED, PGP_AUTOCRYPT));
    let Some(SigningStatus::PgpValid { signer, key_id, key_from }) = f.signature(doc) else {
        panic!("not valid: {:?}", f.signature(doc));
    };
    assert_eq!(signer, "anna@petrova.example");
    assert_eq!(key_id.len(), 16);
    assert_eq!(key_from, PgpKeyOrigin::SenderMail);
}

#[test]
fn a_key_learned_from_one_message_checks_the_next() {
    let mut f = Fixture::new();
    let later = f.inbox(&with_headers(VOUCHED, PGP_SIGNED));
    assert_eq!(f.signature(later), Some(SigningStatus::NoKey { from: "anna@petrova.example".into() }));
    // The key arrives with another message and is learned as it is stored.
    f.inbox(&with_headers(VOUCHED, PGP_AUTOCRYPT));
    assert!(matches!(f.signature(later), Some(SigningStatus::PgpValid { .. })));
}

#[test]
fn a_key_is_not_learned_from_a_sender_nobody_vouches_for() {
    let mut f = Fixture::new();
    // No provider result at all, a failed one, and Junk.
    let bare = f.inbox(PGP_AUTOCRYPT);
    let failed = f.inbox(&with_headers(&VOUCHED.replace("dmarc=pass", "dmarc=fail"), PGP_AUTOCRYPT));
    let junk = f.junk;
    let spam = f.store(junk, &with_headers(VOUCHED, &replaced(PGP_AUTOCRYPT, "pgp-autocrypt.eml@", "spam@")));
    for doc in [bare, failed, spam] {
        assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: "anna@petrova.example".into() }));
    }
    // Opened from a file: nothing vouches for it either.
    let file = f.core.open_message_file(with_headers(VOUCHED, PGP_AUTOCRYPT)).unwrap().doc_id;
    assert_eq!(f.signature(file), Some(SigningStatus::NoKey { from: "anna@petrova.example".into() }));
}

#[test]
fn a_changed_pgp_message_is_not_valid() {
    let mut f = Fixture::new();
    f.inbox(&with_headers(VOUCHED, PGP_AUTOCRYPT));
    let changed = replaced(&replaced(PGP_SIGNED, "next mail", "next mall"), "pgp-signed.eml@", "changed@");
    let doc = f.inbox(&with_headers(VOUCHED, &changed));
    assert_eq!(f.signature(doc), Some(SigningStatus::Invalid));
}

#[test]
fn a_pgp_signature_by_another_address_is_named_as_such() {
    let mut f = Fixture::new();
    // Billing's key becomes known through billing's own mail.
    let keydata = base64::engine::general_purpose::STANDARD.encode(BILLING_KEY);
    let from_billing = format!(
        "{VOUCHED}Autocrypt: addr=billing@petrova.example; keydata={keydata}\r\nFrom: billing@petrova.example\r\n\
         Message-ID: <b1@petrova.example>\r\nSubject: Hello\r\n\r\nHello\r\n"
    );
    f.inbox(from_billing.as_bytes());
    let doc = f.inbox(&with_headers(VOUCHED, PGP_OTHER_ADDRESS));
    assert_eq!(
        f.signature(doc),
        Some(SigningStatus::OtherAddress {
            signer: "billing@petrova.example".into(),
            from: "anna@petrova.example".into()
        })
    );
}

#[test]
fn a_signature_needs_one_sender() {
    let mut f = Fixture::new();
    let two = replaced(PGP_AUTOCRYPT, "From: Anna Petrova <anna@petrova.example>", "From: anna@petrova.example, x@y.example");
    let doc = f.inbox(&with_headers(VOUCHED, &two));
    assert_eq!(f.signature(doc), None);
}

#[test]
fn the_signature_file_is_not_listed_as_an_attachment() {
    let mut f = Fixture::new();
    for raw in [PGP_SIGNED, SMIME_SIGNED] {
        let doc = f.inbox(raw);
        let details = f.core.message_details(doc).unwrap();
        assert!(details.attachments.is_empty(), "{:?}", details.attachments);
        assert_eq!(f.core.attachment(doc, 0).unwrap(), None);
        let summary = &f.core.store().summaries(&[doc]).unwrap()[0];
        assert!(!summary.has_attachments);
    }
}

#[cfg(target_os = "macos")]
mod smime {
    use super::*;

    #[test]
    fn a_signature_holds_for_the_sender_and_the_certificate_is_kept() {
        let mut f = Fixture::new();
        let doc = f.inbox(SMIME_SIGNED);
        let Some(SigningStatus::SmimeValid { signer, issuer, valid_until }) = f.signature(doc) else {
            panic!("not valid: {:?}", f.signature(doc));
        };
        assert_eq!(signer, "anna@petrova.example");
        assert_eq!(issuer, "Petrova Studio CA");
        assert!(valid_until > 1_800_000_000);
        assert_eq!(f.core.store().smime_certificates("anna@petrova.example").unwrap().len(), 1);
    }

    #[test]
    fn the_roots_of_this_mac_decide_without_extra_roots() {
        let mut f = Fixture::new();
        let doc = f.inbox(SMIME_SIGNED);
        assert_eq!(
            f.core.signing_status(doc).unwrap(),
            Some(SigningStatus::Untrusted { issuer: "Petrova Studio CA".into() })
        );
        assert!(f.core.store().smime_certificates("anna@petrova.example").unwrap().is_empty());
    }

    #[test]
    fn changed_expired_and_foreign_signatures_are_told_apart() {
        let mut f = Fixture::new();
        let changed = f.inbox(&replaced(SMIME_SIGNED, "ready to sign", "ready to burn"));
        assert_eq!(f.signature(changed), Some(SigningStatus::Invalid));
        let expired = f.inbox(SMIME_EXPIRED);
        assert_eq!(f.signature(expired), Some(SigningStatus::Expired { expired: 1_609_459_200 }));
        let other = f.inbox(SMIME_OTHER_ADDRESS);
        assert_eq!(
            f.signature(other),
            Some(SigningStatus::OtherAddress {
                signer: "billing@petrova.example".into(),
                from: "anna@petrova.example".into()
            })
        );
        assert!(f.core.store().smime_certificates("anna@petrova.example").unwrap().is_empty());
        assert!(f.core.store().smime_certificates("billing@petrova.example").unwrap().is_empty());
    }

    #[test]
    fn mail_wrapped_in_its_signature_can_be_read_and_checked() {
        let mut f = Fixture::new();
        let doc = f.inbox(SMIME_OPAQUE);
        assert!(matches!(f.signature(doc), Some(SigningStatus::SmimeValid { .. })));
        // The reader, the list row and the search index see the text inside.
        let details = f.core.message_details(doc).unwrap();
        assert_eq!(details.subject, "Signed with S/MIME");
        assert_eq!(details.body_text.trim(), "The contract is ready to sign.\r\nAnna");
        assert!(details.attachments.is_empty(), "{:?}", details.attachments);
        assert!(f.core.render_message(doc, false).unwrap().document.contains("The contract is ready to sign."));
        let summary = &f.core.store().summaries(&[doc]).unwrap()[0];
        assert!(summary.preview.contains("The contract is ready to sign."), "{:?}", summary.preview);
        assert!(!summary.has_attachments);
        while f.core.index_pending(10).unwrap() > 0 {}
        assert_eq!(f.core.search("contract", 10, 0).unwrap().rows.len(), 1);
        // The source is still what was sent.
        assert_eq!(f.core.raw_message(doc).unwrap(), SMIME_OPAQUE);
    }
}
