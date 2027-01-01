//! The user's own OpenPGP-signed mail: it is checked with the key held for
//! their account, without the key ever having arrived by mail. The keys
//! are made here; the user's Keychain is not touched.

use std::time::Duration;

use base64::Engine;
use forge::Forge;
use pgp::composed::{Deserializable, SignedPublicKey, SignedSecretKey};
use pgp::ser::Serialize;
use rimu_core::{
    generate_pgp_key, Core, Draft, OutgoingSigning, OwnPgpKey, PgpKeyOrigin, SignedForSending, SigningStatus,
    SigningUnchecked,
};
use rimu_model::{Address, DocId};
use rimu_store::{AccountId, Flags, Location, MailboxRole};

#[path = "../../rimu-crypto/tests/forge/mod.rs"]
mod forge;

/// The account's address.
const ME: &str = "reader@rimu.example";

/// The address of a second account.
const OTHER: &str = "other@rimu.example";

/// An account that signs with its own key.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its key.
    key: OwnPgpKey,
    /// The next UID to hand out.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with the account and its key. Returns the fixture.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account(ME, "Reader").unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        core.set_pgp_keys_read(true);
        core.set_smime_identities(Vec::new());
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_key(account, Some(&key.secret)));
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        Self { _dir: dir, core, account, key, next_uid: 1 }
    }

    /// Write a message on the account and sign it as sending does. Returns
    /// the bytes handed to the server.
    fn signed(&self) -> Vec<u8> {
        let draft = Draft {
            account: self.account,
            from: None,
            to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Invoice".into(),
            markdown: "The invoice looks right.".into(),
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        let id = self.core.send(&draft, Duration::ZERO).unwrap();
        assert!(self.core.store().claim_outgoing(id).unwrap());
        let item = self.core.store().outgoing(id).unwrap().unwrap();
        let raw = self.core.store().outgoing_raw(id).unwrap();
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
        match self.core.sign_for_sending(id, &raw, &item.mail_from, now).unwrap() {
            SignedForSending::Signed(signed) => signed,
            outcome => panic!("not signed: {outcome:?}"),
        }
    }

    /// Store a message the way sync does, in the mailbox of a role.
    /// Returns its id.
    fn store(&mut self, role: MailboxRole, name: &str, raw: &[u8]) -> DocId {
        let mailbox = self.core.store().upsert_mailbox(self.account, name, Some(role)).unwrap();
        let location = Location { mailbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }

    /// Store a message in the Inbox. Returns its id.
    fn inbox(&mut self, raw: &[u8]) -> DocId {
        self.store(MailboxRole::Inbox, "INBOX", raw)
    }

    /// What the signature of a message says.
    fn signature(&self, doc: DocId) -> Option<SigningStatus> {
        self.core.signing_status(doc).unwrap()
    }

    /// The status of a signature that holds, by the account's own key.
    fn good(&self) -> Option<SigningStatus> {
        Some(SigningStatus::PgpValid {
            signer: ME.into(),
            key_id: self.key.key_id.clone(),
            key_from: PgpKeyOrigin::OwnKey,
        })
    }
}

/// Replace text in a raw message, wherever it stands.
///
/// Inputs: the message, the text to find (present at least once) and its
/// replacement. Returns the changed message.
fn replaced(raw: &[u8], from: &str, to: &str) -> Vec<u8> {
    let text = String::from_utf8(raw.to_vec()).unwrap();
    assert!(text.contains(from), "{from:?} in {text}");
    text.replace(from, to).into_bytes()
}

/// The user's mail, in Sent, that announces a copy of a key.
///
/// Inputs: the public key. Returns the raw message.
fn announcing(key: &[u8]) -> Vec<u8> {
    let keydata = base64::engine::general_purpose::STANDARD.encode(key);
    format!(
        "Autocrypt: addr={ME}; keydata={keydata}\r\nFrom: {ME}\r\n\
         Message-ID: <announcing@rimu.example>\r\nSubject: Hello\r\n\r\nHello\r\n"
    )
    .into_bytes()
}

#[test]
fn mail_signed_with_the_accounts_own_key_holds_in_sent_and_in_the_inbox() {
    let mut f = Fixture::new();
    let sent = f.signed();
    let doc = f.store(MailboxRole::Sent, "[Gmail]/Sent Mail", &sent);
    assert_eq!(f.signature(doc), f.good());
    // A message to oneself that nobody vouches for: the key is what counts.
    let to_self = f.signed();
    let doc = f.inbox(&to_self);
    assert_eq!(f.signature(doc), f.good());
    // Opened from a file as well.
    let file = f.core.open_message_file(f.signed()).unwrap().doc_id;
    assert_eq!(f.signature(file), f.good());
}

#[test]
fn own_mail_changed_after_it_was_signed_is_not_valid() {
    let mut f = Fixture::new();
    let changed = replaced(&f.signed(), "looks right", "looks wrong");
    let doc = f.inbox(&changed);
    assert_eq!(f.signature(doc), Some(SigningStatus::Invalid));
}

#[test]
fn the_own_key_does_not_speak_for_an_address_it_does_not_name() {
    let mut f = Fixture::new();
    let forged = replaced(&f.signed(), ME, "boss@rimu.example");
    let doc = f.inbox(&forged);
    assert_eq!(
        f.signature(doc),
        Some(SigningStatus::OtherAddress { signer: ME.into(), from: "boss@rimu.example".into() })
    );
}

#[test]
fn a_key_that_was_taken_away_no_longer_checks_anything() {
    let mut f = Fixture::new();
    let signed = f.signed();
    let doc = f.inbox(&signed);
    assert_eq!(f.signature(doc), f.good());
    let no_key = Some(SigningStatus::NoKey { from: ME.into() });
    f.core.set_pgp_secret_key(f.account, None);
    assert_eq!(f.signature(doc), no_key);
    // Another key for the same address did not make this signature.
    let newer = generate_pgp_key("Reader", ME).unwrap();
    assert!(f.core.set_pgp_secret_key(f.account, Some(&newer.secret)));
    assert_eq!(f.signature(doc), no_key);
    let secret = f.key.secret.clone();
    assert!(f.core.set_pgp_secret_key(f.account, Some(&secret)));
    assert_eq!(f.signature(doc), f.good());
}

#[test]
fn a_key_of_another_account_of_the_user_counts_while_that_account_is_here() {
    let mut f = Fixture::new();
    let signed = f.signed();
    let doc = f.inbox(&signed);
    let other = f.core.store().add_account(OTHER, "Other").unwrap();
    let secret = f.key.secret.clone();
    f.core.set_pgp_secret_key(f.account, None);
    assert!(f.core.set_pgp_secret_key(other, Some(&secret)));
    assert_eq!(f.signature(doc), f.good());
    f.core.store().remove_account(other).unwrap();
    assert_eq!(f.signature(doc), Some(SigningStatus::NoKey { from: ME.into() }));
}

#[test]
fn the_own_key_stays_the_users_when_it_also_arrived_by_mail() {
    let mut f = Fixture::new();
    let signed = f.signed();
    let doc = f.inbox(&signed);
    let public = public_key(&f.key).to_bytes().unwrap();
    f.store(MailboxRole::Sent, "[Gmail]/Sent Mail", &announcing(&public));
    assert_eq!(f.signature(doc), f.good());
}

#[test]
fn a_revocation_that_arrived_by_mail_ends_the_own_key_too() {
    let mut f = Fixture::new();
    let signed = f.signed();
    let doc = f.inbox(&signed);
    assert_eq!(f.signature(doc), f.good());
    // The copy in Settings does not know that the key was given up.
    let forge = Forge { secret: secret_key(&f.key) };
    let mut public = public_key(&f.key);
    public.details.revocation_signatures.push(forge.key_revocation(forge::year(2026)));
    let revoked = announcing(&public.to_bytes().unwrap());
    f.store(MailboxRole::Sent, "[Gmail]/Sent Mail", &revoked);
    assert_eq!(f.signature(doc), Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood }));
}

#[test]
fn a_signature_inside_the_encryption_is_checked_with_the_own_key() {
    let mut f = Fixture::new();
    let forge = Forge { secret: secret_key(&f.key) };
    let inside = b"Content-Type: text/plain\r\n\r\nThe gate code is 9913.\r\n";
    let armored = forge.signed_and_encrypted(inside, &f.key.secret).replace('\n', "\r\n");
    let message = format!(
        "From: {ME}\r\nTo: {ME}\r\nSubject: ...\r\nMessage-ID: <note@rimu.example>\r\nMIME-Version: 1.0\r\n\
         Content-Type: multipart/encrypted;\r\n protocol=\"application/pgp-encrypted\"; boundary=\"enc\"\r\n\r\n\
         --enc\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\r\n\
         --enc\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\r\n\
         {armored}\r\n--enc--\r\n"
    );
    let doc = f.inbox(message.as_bytes());
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The gate code is 9913."));
    assert_eq!(f.signature(doc), f.good());
}

/// The secret key of a key made by the core.
fn secret_key(key: &OwnPgpKey) -> SignedSecretKey {
    SignedSecretKey::from_reader_single(std::io::Cursor::new(&key.secret)).unwrap().0
}

/// The public key of a key made by the core.
fn public_key(key: &OwnPgpKey) -> SignedPublicKey {
    SignedPublicKey::from_string(&key.public_armored).unwrap().0
}
