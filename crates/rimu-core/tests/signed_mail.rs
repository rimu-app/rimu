//! End-to-end tests for signed mail: store the sample messages of
//! `rimu-crypto` the way sync does and ask what their signatures say.

use base64::Engine;
use rimu_core::{Core, PgpKeyOrigin, RemoteState, SenderKeyImport, SenderTrust, SigningStatus, SigningUnchecked};
use rimu_model::DocId;
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

const PGP_SIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-signed.eml");
const PGP_AUTOCRYPT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-autocrypt.eml");
const PGP_OTHER_ADDRESS: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-other-address.eml");
const PGP_TWO_ADDRESSES: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-two-addresses.eml");
const TWO_ADDRESSES_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-two-addresses.key");
const IVAN_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-ivan.key");
const IVAN_REVOKED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-ivan-revoked.key");
const PGP_IVAN: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-ivan.eml");
const PGP_SHA1: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-sha1.eml");
const BILLING_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-billing.key");
const ANNA_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-anna.key");
const VERA_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-vera.key");
const PGP_VERA_EARLY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-vera-early.eml");
const RITA_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-rita.key");
const RITA_REVOKED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-rita-revoked.key");
const PGP_RITA: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-rita.eml");
const NINA_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-nina.key");
const NINA_RENEWED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-nina-renewed.key");
const PGP_NINA: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-nina.eml");
const IVAN_SECOND_SUBKEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-ivan-second-subkey.key");
const PGP_IVAN_SECOND_SUBKEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-ivan-second-subkey.eml");
const READER_SECRET: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
const SMIME_ENCRYPT_ONLY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-encrypt-only.eml");
const SMIME_OPAQUE_ATTACHMENT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque-attachment.eml");
const SMIME_ROOT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-ca.der");
const SMIME_SIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signed.eml");
const SMIME_OPAQUE: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque.eml");
const SMIME_OPAQUE_INNER_FROM: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque-inner-from.eml");
const SMIME_OTHER_ADDRESS: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-other-address.eml");
const SMIME_EXPIRED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-expired.eml");

/// Gmail's word that a message came from petrova.example.
const VOUCHED: &str =
    "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@petrova.example;\r\n       \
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
fn a_key_file_added_for_the_sender_checks_their_mail() {
    let mut f = Fixture::new();
    let doc = f.inbox(PGP_SIGNED);
    let from = "anna@petrova.example";
    assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: from.into() }));

    assert_eq!(f.core.add_sender_key(ANNA_KEY, "Anna@Petrova.example").unwrap(), SenderKeyImport::Added);
    let Some(SigningStatus::PgpValid { signer, key_from, .. }) = f.signature(doc) else {
        panic!("not valid: {:?}", f.signature(doc));
    };
    assert_eq!(signer, from);
    assert_eq!(key_from, PgpKeyOrigin::File);
    assert_eq!(f.core.add_sender_key(ANNA_KEY, from).unwrap(), SenderKeyImport::Added, "again changes nothing");
}

#[test]
fn a_key_file_that_does_not_fit_the_sender_is_not_kept() {
    let mut f = Fixture::new();
    let doc = f.inbox(PGP_SIGNED);
    let from = "anna@petrova.example";
    assert_eq!(f.core.add_sender_key(b"hello", from).unwrap(), SenderKeyImport::NotAKey);
    assert_eq!(f.core.add_sender_key(READER_SECRET, from).unwrap(), SenderKeyImport::NotAKey, "a secret key");
    assert_eq!(f.core.add_sender_key(IVAN_KEY, from).unwrap(), SenderKeyImport::OtherAddress);
    assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: from.into() }));
}

/// A key for `rémi@` neither signs mail from `Rémi@` nor is taken for it.
#[test]
fn a_key_belongs_to_the_mailbox_it_names() {
    let mut f = Fixture::new();
    let secret = rimu_crypto::PgpSecretKey::generate("", "rémi@petrova.example").unwrap();
    let key = secret.public_key().to_bytes();
    assert_eq!(f.core.add_sender_key(&key, "Rémi@petrova.example").unwrap(), SenderKeyImport::OtherAddress);
    let mine = announcing("rémi@petrova.example", &key, "mine");
    f.inbox(&mine);
    f.inbox(&announcing("Rémi@petrova.example", &key, "theirs"));
    let known = f.core.store().pgp_keys_with_ids(&secret.public_key().key_ids()).unwrap();
    let named: Vec<&str> = known[0].addresses.iter().map(|address| address.email.as_str()).collect();
    assert!(named.contains(&"rémi@petrova.example"), "{named:?}");
    assert!(!f.core.add_sender_key(&key, "rémi@petrova.example").is_err());
}

#[test]
fn a_key_file_speaks_only_for_the_sender_it_was_added_for() {
    let mut f = Fixture::new();
    let doc = f.inbox(PGP_TWO_ADDRESSES);
    let Some(SigningStatus::NoKey { from }) = f.signature(doc) else { panic!("{:?}", f.signature(doc)) };
    let key = rimu_crypto::PgpKey::from_bytes(TWO_ADDRESSES_KEY).unwrap();
    let other = key.emails().iter().find(|email| **email != from).unwrap();
    assert_eq!(f.core.add_sender_key(TWO_ADDRESSES_KEY, other).unwrap(), SenderKeyImport::Added);
    assert_eq!(f.signature(doc), Some(SigningStatus::OtherAddress { signer: other.clone(), from: from.clone() }));
    assert_eq!(f.core.add_sender_key(TWO_ADDRESSES_KEY, &from).unwrap(), SenderKeyImport::Added);
    assert!(matches!(f.signature(doc), Some(SigningStatus::PgpValid { .. })));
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

/// A vouched-for message that announces a key in its `Autocrypt` header.
///
/// Inputs: the sender's address, the key and a word for the message id.
/// Returns the raw message.
fn announcing(address: &str, key: &[u8], id: &str) -> Vec<u8> {
    let keydata = base64::engine::general_purpose::STANDARD.encode(key);
    // The provider vouches for the address's own domain.
    let domain = address.rsplit('@').next().unwrap();
    let vouched = VOUCHED.replace("petrova.example", domain);
    format!(
        "{vouched}Autocrypt: addr={address}; keydata={keydata}\r\nFrom: {address}\r\n\
         Message-ID: <{id}@petrova.example>\r\nSubject: Hello\r\n\r\nHello\r\n"
    )
    .into_bytes()
}

#[test]
fn a_signature_that_is_passed_over_says_why_and_not_that_a_key_is_missing() {
    let mut f = Fixture::new();
    // The signature is made with SHA-1. With or without the sender's
    // key it is not relied on, and a key is not what is missing.
    let doc = f.inbox(&with_headers(VOUCHED, PGP_SHA1));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::WeakHash }));
    f.inbox(&announcing("billing@petrova.example", BILLING_KEY, "b1"));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::WeakHash }));
}

#[test]
fn a_key_does_not_speak_for_an_address_that_never_announced_it() {
    let mut f = Fixture::new();
    // The key names team@ and mira@ in its user ids; only team@ announces it.
    f.inbox(&announcing("team@petrova.example", TWO_ADDRESSES_KEY, "t1"));
    let doc = f.inbox(&with_headers(VOUCHED, PGP_TWO_ADDRESSES));
    assert_eq!(
        f.signature(doc),
        Some(SigningStatus::OtherAddress {
            signer: "team@petrova.example".into(),
            from: "mira@petrova.example".into()
        })
    );
    // Mail in Junk and mail nobody vouches for do not make mira@ an owner.
    let junk = f.junk;
    f.store(junk, &announcing("mira@petrova.example", TWO_ADDRESSES_KEY, "m-junk"));
    let unvouched = announcing("mira@petrova.example", TWO_ADDRESSES_KEY, "m-bare");
    f.inbox(&unvouched[VOUCHED.len()..]);
    assert!(matches!(f.signature(doc), Some(SigningStatus::OtherAddress { .. })));
    // mira@'s own vouched-for mail announces the same key: now it is hers too.
    f.inbox(&announcing("mira@petrova.example", TWO_ADDRESSES_KEY, "m1"));
    let Some(SigningStatus::PgpValid { signer, .. }) = f.signature(doc) else {
        panic!("not valid: {:?}", f.signature(doc));
    };
    assert_eq!(signer, "mira@petrova.example");
}

#[test]
fn an_address_missing_from_the_key_is_not_its_owner() {
    let mut f = Fixture::new();
    // anna@ announces billing's key, which does not name her.
    f.inbox(&announcing("anna@petrova.example", BILLING_KEY, "a1"));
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
fn news_of_a_known_key_is_kept_and_older_mail_does_not_undo_it() {
    let mut f = Fixture::new();
    f.inbox(&announcing("ivan@petrova.example", IVAN_KEY, "i1"));
    let doc = f.inbox(&with_headers(VOUCHED, PGP_IVAN));
    assert!(matches!(f.signature(doc), Some(SigningStatus::PgpValid { .. })));
    // A later message carries the key with its signing subkey revoked.
    f.inbox(&announcing("ivan@petrova.example", IVAN_REVOKED, "i2"));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
    // The first copy of the key arrives again; the revocation stays.
    f.inbox(&announcing("ivan@petrova.example", IVAN_KEY, "i3"));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
}

#[test]
fn a_signature_needs_one_sender() {
    let mut f = Fixture::new();
    let two =
        replaced(PGP_AUTOCRYPT, "From: Anna Petrova <anna@petrova.example>", "From: anna@petrova.example, x@y.example");
    let doc = f.inbox(&with_headers(VOUCHED, &two));
    assert_eq!(f.signature(doc), None);
    // Two From fields: readers disagree about which one counts.
    let twice = with_headers("From: Boss <boss@bank.example>\r\n", &with_headers(VOUCHED, PGP_AUTOCRYPT));
    let doc = f.inbox(&replaced(&twice, "pgp-autocrypt.eml@", "twice@"));
    assert_eq!(f.signature(doc), None);
}

#[test]
fn two_from_fields_are_nobodys_verified_mail() {
    let mut f = Fixture::new();
    f.core.set_remote_sender("anna@petrova.example", true).unwrap();
    f.core.set_remote_sender("boss@bank.example", true).unwrap();
    let html = "From: Anna Petrova <anna@petrova.example>\r\nMessage-ID: <one@petrova.example>\r\n\
                Subject: Plan\r\nContent-Type: text/html\r\n\r\n\
                <p>Plan</p><img src=\"https://petrova.example/plan.png\" width=\"600\" height=\"400\">\r\n";
    let one = f.inbox(&with_headers(VOUCHED, html.as_bytes()));
    let rendered = f.core.render_message(one, false).unwrap();
    assert_eq!(rendered.sender_trust, SenderTrust::Verified);
    assert_eq!(rendered.remote, RemoteState::AlwaysForSender);
    // A second From field, before or after: whichever one a reader shows,
    // the provider's word is not about a message with two.
    let twice = html.replace("<one@", "<two@");
    for raw in [
        with_headers("From: Boss <boss@bank.example>\r\n", &with_headers(VOUCHED, twice.as_bytes())),
        with_headers(VOUCHED, twice.replace("Subject:", "From: Boss <boss@bank.example>\r\nSubject:").as_bytes()),
    ] {
        let doc = f.inbox(&raw);
        let rendered = f.core.render_message(doc, false).unwrap();
        assert_eq!(rendered.sender_trust, SenderTrust::NotVerified);
        assert_eq!(rendered.remote, RemoteState::Blocked);
    }
    // And such a message teaches no key.
    let key = base64::engine::general_purpose::STANDARD.encode(ANNA_KEY);
    let announce = format!("Autocrypt: addr=anna@petrova.example; keydata={key}\r\n");
    f.inbox(&with_headers(
        &announce,
        &with_headers("From: x@y.example\r\n", &with_headers(VOUCHED, html.replace("<one@", "<three@").as_bytes())),
    ));
    let signed = f.inbox(&with_headers(VOUCHED, PGP_SIGNED));
    assert_eq!(f.signature(signed), Some(SigningStatus::NoKey { from: "anna@petrova.example".into() }));
}

#[test]
fn a_message_opened_from_a_file_teaches_no_key_and_owns_none() {
    let mut f = Fixture::new();
    let file = f.core.open_message_file(announcing("anna@petrova.example", ANNA_KEY, "file")).unwrap().doc_id;
    assert_eq!(f.signature(file), None);
    let doc = f.inbox(&with_headers(VOUCHED, PGP_SIGNED));
    assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: "anna@petrova.example".into() }));
    // A signed file is checked with the keys stored mail taught.
    f.inbox(&announcing("anna@petrova.example", ANNA_KEY, "a1"));
    let signed_file = f.core.open_message_file(PGP_SIGNED.to_vec()).unwrap().doc_id;
    assert!(matches!(f.signature(signed_file), Some(SigningStatus::PgpValid { .. })));
}

#[test]
fn an_address_the_key_gained_later_did_not_sign_earlier_mail() {
    let mut f = Fixture::new();
    // Both of the key's addresses announce it.
    f.inbox(&announcing("vera@petrova.example", VERA_KEY, "v1"));
    f.inbox(&announcing("vera@lind.example", VERA_KEY, "v2"));
    // Signed in June 2024 as vera@lind.example, which the key named from 2025.
    let doc = f.inbox(&with_headers(&VOUCHED.replace("petrova.example", "lind.example"), PGP_VERA_EARLY));
    assert_eq!(
        f.signature(doc),
        Some(SigningStatus::OtherAddress { signer: "vera@petrova.example".into(), from: "vera@lind.example".into() })
    );
}

#[test]
fn a_copy_that_revokes_the_address_is_news_too() {
    let mut f = Fixture::new();
    f.inbox(&announcing("rita@berg.example", RITA_KEY, "r1"));
    let doc = f.inbox(&with_headers(&VOUCHED.replace("petrova.example", "berg.example"), PGP_RITA));
    assert!(matches!(f.signature(doc), Some(SigningStatus::PgpValid { .. })), "{:?}", f.signature(doc));
    // Her next mail carries the key with that address revoked.
    f.inbox(&announcing("rita@berg.example", RITA_REVOKED, "r2"));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
    // The first copy again changes nothing.
    f.inbox(&announcing("rita@berg.example", RITA_KEY, "r3"));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
}

#[test]
fn a_later_copy_brings_a_new_subkey_and_a_later_end() {
    let mut f = Fixture::new();
    f.inbox(&announcing("ivan@petrova.example", IVAN_KEY, "i1"));
    let doc = f.inbox(&with_headers(VOUCHED, PGP_IVAN_SECOND_SUBKEY));
    assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: "ivan@petrova.example".into() }));
    f.inbox(&announcing("ivan@petrova.example", IVAN_SECOND_SUBKEY, "i2"));
    assert!(matches!(f.signature(doc), Some(SigningStatus::PgpValid { .. })));
    // A subkey that had run out when the message was signed, then the
    // copy of the key that renews it.
    f.inbox(&announcing("nina@petrova.example", NINA_KEY, "n1"));
    let doc = f.inbox(&with_headers(VOUCHED, PGP_NINA));
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
    f.inbox(&announcing("nina@petrova.example", NINA_RENEWED, "n2"));
    assert!(matches!(f.signature(doc), Some(SigningStatus::PgpValid { .. })));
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
    #[test]
    fn a_certificate_that_may_not_sign_is_not_kept() {
        let mut f = Fixture::new();
        let doc = f.inbox(SMIME_ENCRYPT_ONLY);
        assert_eq!(f.signature(doc), Some(SigningStatus::Untrusted { issuer: "Petrova Studio CA".into() }));
        assert!(f.core.store().smime_certificates("anna@petrova.example").unwrap().is_empty());
    }

    #[test]
    fn a_signature_whose_content_is_missing_leaves_the_message_readable() {
        let mut f = Fixture::new();
        // The signature of a detached message, sent as if the mail were
        // wrapped inside it.
        let Some(rimu_mime::SignedMessage::Detached { signature, .. }) = rimu_mime::signed_message(SMIME_SIGNED) else {
            panic!("not detached")
        };
        let body = base64::engine::general_purpose::STANDARD.encode(signature);
        let raw = format!(
            "From: Anna Petrova <anna@petrova.example>\r\nSubject: Empty inside\r\nMessage-ID: <empty@petrova.example>\r\n\
             MIME-Version: 1.0\r\nContent-Type: application/pkcs7-mime; smime-type=signed-data; name=\"smime.p7m\"\r\n\
             Content-Transfer-Encoding: base64\r\n\r\n{body}\r\n"
        );
        let doc = f.inbox(raw.as_bytes());
        assert_eq!(f.signature(doc), None);
        let details = f.core.message_details(doc).unwrap();
        assert_eq!(details.subject, "Empty inside");
        // It reads like any message that carries a file and no text: the
        // file is listed below an empty body.
        f.core.render_message(doc, false).unwrap();
        assert_eq!(details.attachments.len(), 1);
        assert_eq!(f.core.raw_message(doc).unwrap(), raw.as_bytes());
        assert!(f.core.store().smime_certificates("anna@petrova.example").unwrap().is_empty());
    }

    #[test]
    fn mail_wrapped_in_its_signature_keeps_its_file() {
        let mut f = Fixture::new();
        let doc = f.inbox(SMIME_OPAQUE_ATTACHMENT);
        assert!(matches!(f.signature(doc), Some(SigningStatus::SmimeValid { .. })));
        let details = f.core.message_details(doc).unwrap();
        let names: Vec<&str> =
            details.attachments.iter().filter_map(|attachment| attachment.filename.as_deref()).collect();
        assert_eq!(names, ["terms.txt"]);
        let file = f.core.attachment(doc, 0).unwrap().expect("the file");
        assert_eq!(String::from_utf8_lossy(&file.data).trim(), "Net 14 days.");
        assert!(f.core.store().summaries(&[doc]).unwrap()[0].has_attachments);
        assert_eq!(f.core.raw_message(doc).unwrap(), SMIME_OPAQUE_ATTACHMENT);
    }

    #[test]
    fn a_wrapped_message_with_two_from_fields_has_no_verified_sender() {
        let mut f = Fixture::new();
        f.core.set_remote_sender("anna@petrova.example", true).unwrap();
        let doc = f.inbox(&with_headers(
            "From: Boss <boss@bank.example>\r\n",
            &with_headers(VOUCHED, SMIME_OPAQUE_INNER_FROM),
        ));
        assert_eq!(f.signature(doc), None);
        let rendered = f.core.render_message(doc, false).unwrap();
        assert_eq!(rendered.sender_trust, SenderTrust::NotVerified);
        assert_ne!(rendered.remote, RemoteState::AlwaysForSender);
    }

    #[test]
    fn header_fields_inside_the_signature_do_not_change_who_the_mail_is_from() {
        let mut f = Fixture::new();
        // The provider vouches for Anna's domain; the part inside claims
        // a verdict for bank.example, which nobody reads.
        f.core.set_remote_sender("boss@bank.example", true).unwrap();
        let vouched = f.inbox(&with_headers(
            VOUCHED,
            &replaced(
                SMIME_OPAQUE_INNER_FROM,
                "Subject: Signed with S/MIME",
                "Subject: Signed with S/MIME\r\nMessage-ID: <vouched@petrova.example>",
            ),
        ));
        let rendered = f.core.render_message(vouched, false).unwrap();
        assert_eq!(rendered.sender.as_deref(), Some("anna@petrova.example"));
        assert_eq!(rendered.sender_trust, SenderTrust::Verified);
        assert_eq!(rendered.remote, RemoteState::Blocked);
        assert!(rendered.has_remote_content);
        let doc = f.inbox(SMIME_OPAQUE_INNER_FROM);
        // Without the provider's word outside, the inner verdict does not
        // make the sender verified.
        assert_eq!(f.core.render_message(doc, false).unwrap().sender_trust, SenderTrust::NotVerified);
        // The signature is Anna's and the mail is Anna's, everywhere.
        assert!(matches!(f.signature(doc), Some(SigningStatus::SmimeValid { .. })));
        let details = f.core.message_details(doc).unwrap();
        assert_eq!(details.from.len(), 1);
        assert_eq!(details.from[0].email.as_deref(), Some("anna@petrova.example"));
        assert!(details.reply_to.is_empty(), "{:?}", details.reply_to);
        assert_eq!(details.subject, "Signed with S/MIME");
        assert_eq!(details.body_text.trim(), "Pay the attached invoice today.");
        let summary = &f.core.store().summaries(&[doc]).unwrap()[0];
        assert_eq!(summary.from_email.as_deref(), Some("anna@petrova.example"));
        let reply = f.core.reply_draft(doc, true).unwrap();
        let to: Vec<Option<&str>> = reply.to.iter().map(|address| address.email.as_deref()).collect();
        assert_eq!(to, vec![Some("anna@petrova.example")]);
        while f.core.index_pending(10).unwrap() > 0 {}
        // Both copies stored above are found by their text, neither by
        // the sender named inside.
        assert_eq!(f.core.search("invoice", 10, 0).unwrap().rows.len(), 2);
        assert_eq!(f.core.search("from:bank.example", 10, 0).unwrap().rows.len(), 0);
        assert_eq!(f.core.raw_message(doc).unwrap(), SMIME_OPAQUE_INNER_FROM);
    }
}
