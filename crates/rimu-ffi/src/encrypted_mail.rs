//! Encrypted mail across the bridge: what became of opening a message,
//! the user's own keys, and the "Search encrypted mail" choice.
//!
//! Secret keys cross the bridge as bytes because the app, not the core,
//! keeps them (in the Keychain): the core makes or reads a key and hands
//! it over, and takes it back at each launch. It writes them nowhere.

use crate::types::{DraftFile, QuotedOriginal};
use crate::unmarked_encrypted_mail::until_shown;
use crate::{Result, Rimu};

/// Which kind of encryption a message uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum EncryptionKind {
    /// OpenPGP (PGP/MIME).
    Pgp,
    /// S/MIME.
    Smime,
}

impl From<rimu_core::EncryptionKind> for EncryptionKind {
    /// Convert the core's value.
    fn from(kind: rimu_core::EncryptionKind) -> Self {
        match kind {
            rimu_core::EncryptionKind::Pgp => Self::Pgp,
            rimu_core::EncryptionKind::Smime => Self::Smime,
        }
    }
}

impl From<EncryptionKind> for rimu_core::EncryptionKind {
    /// Convert to the core's value.
    fn from(kind: EncryptionKind) -> Self {
        match kind {
            EncryptionKind::Pgp => Self::Pgp,
            EncryptionKind::Smime => Self::Smime,
        }
    }
}

/// How a draft answers a message.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AnswerKind {
    /// A reply, to the sender or to everyone.
    Reply,
    /// A forward.
    Forward,
}

impl From<AnswerKind> for rimu_core::AnswerKind {
    /// Convert to the core's value.
    fn from(kind: AnswerKind) -> Self {
        match kind {
            AnswerKind::Reply => Self::Reply,
            AnswerKind::Forward => Self::Forward,
        }
    }
}

/// What a reply to or a forward of an encrypted message leaves out.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EncryptedOriginal {
    /// The draft's subject with the original's own subject in it.
    pub subject: String,
    /// The subject the draft has while the original is left out.
    pub withheld_subject: String,
    /// The original, decrypted, for [`crate::DraftInfo::quoted`].
    pub quoted: QuotedOriginal,
    /// The files that go with it: the images its text shows, and for a
    /// forward its attachments.
    pub attachments: Vec<DraftFile>,
}

impl From<rimu_core::EncryptedOriginal> for EncryptedOriginal {
    /// Convert the core's record.
    fn from(original: rimu_core::EncryptedOriginal) -> Self {
        Self {
            subject: original.subject,
            withheld_subject: original.withheld_subject,
            quoted: original.quoted.into(),
            attachments: original.attachments.into_iter().map(DraftFile::from).collect(),
        }
    }
}

/// What became of opening an encrypted message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum EncryptionStatus {
    /// Opened with one of the user's OpenPGP keys.
    OpenedPgp {
        /// The key's id: 16 upper-case hex characters.
        key_id: String,
    },
    /// Opened with one of the user's S/MIME certificates.
    OpenedSmime {
        /// Who issued the certificate; may be empty.
        issuer: String,
    },
    /// None of the user's keys opens it.
    NoKey {
        /// The kind of key that is missing.
        kind: EncryptionKind,
        /// The address of the account the message belongs to; empty for
        /// a message opened from a file.
        address: String,
    },
    /// It should open and does not: changed or cut short. Nothing of it
    /// is shown.
    Damaged,
}

impl From<rimu_core::EncryptionStatus> for EncryptionStatus {
    /// Convert the core's value.
    fn from(status: rimu_core::EncryptionStatus) -> Self {
        match status {
            rimu_core::EncryptionStatus::OpenedPgp { key_id } => Self::OpenedPgp { key_id },
            rimu_core::EncryptionStatus::OpenedSmime { issuer } => Self::OpenedSmime { issuer },
            rimu_core::EncryptionStatus::NoKey { kind, address } => Self::NoKey { kind: kind.into(), address },
            rimu_core::EncryptionStatus::Damaged => Self::Damaged,
        }
    }
}

/// What can be said and handed out of one of the user's OpenPGP keys.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PgpKeyInfo {
    /// The key's id: 16 upper-case hex characters.
    pub key_id: String,
    /// The key's fingerprint, upper-case hex.
    pub fingerprint: String,
    /// The mail addresses the key names (`rimu_model::mailbox_as_kept`).
    pub emails: Vec<String>,
    /// The public half as an ASCII-armored text file, for "Export Public
    /// Key…".
    pub public_armored: String,
}

/// A key just made or read from a file, for the app to keep.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NewPgpKey {
    /// The key with its secret half, unlocked: what goes in the Keychain
    /// and back to [`Rimu::set_pgp_secret_key`].
    pub secret: Vec<u8>,
    /// What the key is.
    pub info: PgpKeyInfo,
}

impl From<rimu_core::OwnPgpKey> for NewPgpKey {
    /// Convert the core's value.
    fn from(key: rimu_core::OwnPgpKey) -> Self {
        Self {
            secret: key.secret,
            info: PgpKeyInfo {
                key_id: key.key_id,
                fingerprint: key.fingerprint,
                emails: key.emails,
                public_armored: key.public_armored,
            },
        }
    }
}

/// What reading a key file came to.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PgpImport {
    /// The key was read (and unlocked, if it was locked).
    Imported {
        /// The key.
        key: NewPgpKey,
    },
    /// The file is not an OpenPGP secret key Rimu can use.
    NotAKey,
    /// The key is locked: ask for its passphrase and try again.
    NeedsPassphrase,
    /// The passphrase given does not open the key.
    WrongPassphrase,
}

/// A certificate of the user's that S/MIME mail is opened with.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OwnSmimeCertificate {
    /// Who issued it; may be empty.
    pub issuer: String,
    /// The end of its validity, Unix seconds.
    pub not_after: i64,
}

#[uniffi::export]
impl Rimu {
    /// What was left out of a reply to or a forward of an encrypted
    /// message, for the user who wants to send it unencrypted.
    ///
    /// Inputs: the id of the message and how it is answered. Returns
    /// `None` when nothing is left out: the message is not encrypted, or
    /// it does not open.
    pub fn encrypted_original(&self, message_id: u64, kind: AnswerKind) -> Result<Option<EncryptedOriginal>> {
        Ok(self.core.encrypted_original(message_id, kind.into())?.map(Into::into))
    }

    /// Make a new OpenPGP key for an account (Ed25519 with a Curve25519
    /// encryption subkey, no expiry, no passphrase).
    ///
    /// Inputs: the name and address to put in the key. Nothing is stored.
    /// Returns the key for the app to keep, or `None` when the address is
    /// empty or the key cannot be made.
    pub fn generate_pgp_key(&self, name: String, email: String) -> Option<NewPgpKey> {
        rimu_core::generate_pgp_key(&name, &email).map(NewPgpKey::from)
    }

    /// Read an OpenPGP secret key from a key file.
    ///
    /// Inputs: the file's bytes (binary or armored) and the passphrase the
    /// user typed, if any. Nothing is stored. Returns the key for the app
    /// to keep, or why it could not be read.
    pub fn import_pgp_key(&self, bytes: Vec<u8>, passphrase: Option<String>) -> PgpImport {
        match rimu_core::import_pgp_key(&bytes, passphrase.as_deref()) {
            Ok(key) => PgpImport::Imported { key: key.into() },
            Err(rimu_core::PgpImportError::NotAKey) => PgpImport::NotAKey,
            Err(rimu_core::PgpImportError::NeedsPassphrase) => PgpImport::NeedsPassphrase,
            Err(rimu_core::PgpImportError::WrongPassphrase) => PgpImport::WrongPassphrase,
        }
    }

    /// Give the core an account's OpenPGP key for this run, or take it
    /// away.
    ///
    /// Inputs: the account's id and the key's stored bytes (`None`
    /// removes it). Kept in memory only. Call
    /// [`Rimu::relist_encrypted_mail`] afterwards, off the main thread.
    /// Returns whether the account now has a key.
    pub fn set_pgp_secret_key(&self, account_id: i64, secret: Option<Vec<u8>>) -> bool {
        self.core.set_pgp_secret_key(rimu_store::AccountId(account_id), secret.as_deref())
    }

    /// The OpenPGP key the core holds for an account.
    ///
    /// Input: the account's id. Returns what the key is, or `None`
    /// when the account has none.
    pub fn pgp_key_info(&self, account_id: i64) -> Option<PgpKeyInfo> {
        self.core.pgp_secret_key(rimu_store::AccountId(account_id)).map(|key| NewPgpKey::from(key).info)
    }

    /// Read the user's S/MIME identities from the Keychain, for opening
    /// S/MIME mail and signing. Asks the user nothing. Call it at launch,
    /// off the main thread, and again when the Accounts settings open and
    /// before a message that could not be signed is retried, so a
    /// certificate added or replaced meanwhile is used without a restart.
    ///
    /// Returns how many identities with a mail address were found; zero
    /// too when the Keychain could not be searched, which the core
    /// remembers (mail to be signed then waits instead of going
    /// unsigned).
    pub fn load_keychain_identities(&self) -> u32 {
        self.core.load_keychain_identities() as u32
    }

    /// The certificate S/MIME mail to an address is opened with.
    ///
    /// Input: the address. Returns the certificate among the loaded
    /// identities that names it, or `None`.
    pub fn smime_certificate(&self, email: String) -> Option<OwnSmimeCertificate> {
        self.core
            .smime_certificate(&email)
            .map(|certificate| OwnSmimeCertificate { issuer: certificate.issuer, not_after: certificate.not_after })
    }

    /// Whether "Search encrypted mail" is on (off until the user turns it
    /// on).
    pub fn search_encrypted_mail(&self) -> bool {
        self.core.search_encrypted_mail()
    }

    /// Whether the store has "Search encrypted mail" as on. Turning it off
    /// is stored a moment after [`Rimu::search_encrypted_mail`] says so, and
    /// lists can show what was inside until then. Returns a storage error if
    /// it cannot be read.
    pub fn stored_search_encrypted_mail(&self) -> Result<bool> {
        Ok(self.core.stored_search_encrypted_mail()?)
    }

    /// Turn "Search encrypted mail" on or off. Stored mail follows before
    /// this returns (each encrypted message is opened again), so call it
    /// off the main thread.
    ///
    /// Input: the new choice. Returns how many stored messages are listed
    /// differently, or a storage error.
    pub fn set_search_encrypted_mail(&self, on: bool) -> Result<u64> {
        let changed = self.core.set_search_encrypted_mail(on)? as u64;
        Ok(changed + until_shown(&self.core)?)
    }

    /// Bring stored encrypted mail in line with the keys of the moment:
    /// call it at launch and after a key was added or removed, off the main
    /// thread. After an upgrade it also waits until the messages whose text
    /// is withheld were looked at.
    ///
    /// Returns how many stored messages are listed differently, or a storage
    /// error.
    pub fn relist_encrypted_mail(&self) -> Result<u64> {
        let changed = self.core.relist_encrypted_mail()? as u64;
        Ok(changed + until_shown(&self.core)?)
    }
}

/// Whether two addresses are one mailbox: what the core compares
/// sending addresses and certificates by (`rimu_model::mailbox_key`).
///
/// Inputs: the two addresses, in any spelling. A domain is the same in
/// its own letters and as A-labels; an ASCII local part is compared
/// without case; a local part with a character outside ASCII exactly, so
/// `Rémi@` and `rémi@` are two mailboxes. Returns whether they are the
/// same mailbox.
#[uniffi::export]
pub fn same_mailbox(one: String, other: String) -> bool {
    rimu_model::same_mailbox(&one, &other)
}

/// Whether an OpenPGP secret key names a mailbox in one of its user ids:
/// whether it is that mailbox's own key, as the core asks before it
/// signs with it.
///
/// Inputs: the key as the app stores it ([`NewPgpKey::secret`]) and the
/// address, in any spelling of its domain. The app asks this of a key
/// it read from a place that does not say whose key it is (a key file
/// of an earlier version, which several addresses shared). Returns
/// false for bytes that are not a key.
#[uniffi::export]
pub fn pgp_key_names_mailbox(secret: Vec<u8>, address: String) -> bool {
    rimu_core::pgp_key_names_mailbox(&secret, &address)
}

#[cfg(test)]
mod tests {
    use super::*;

    const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
    const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");

    #[test]
    fn a_saved_answer_to_encrypted_mail_is_still_known_as_one() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("reader@rimu.example", "Reader").unwrap();
        assert!(rimu.core.set_pgp_secret_key(account, Some(READER_KEY)));
        let id = rimu.open_message_file(PGP_ENCRYPTED.to_vec()).unwrap().id;

        let mut reply = rimu.reply_draft(id, false).unwrap();
        assert!(reply.answers_encrypted);
        assert_eq!(reply.quoted, None);
        let saved = rimu.save_draft(None, reply.clone()).unwrap();
        assert!(rimu.load_draft(saved).unwrap().answers_encrypted);

        // With the original included it is saved with it, and still known.
        let original = rimu.encrypted_original(id, AnswerKind::Reply).unwrap().unwrap();
        reply.quoted = Some(original.quoted);
        rimu.save_draft(Some(saved), reply).unwrap();
        let loaded = rimu.load_draft(saved).unwrap();
        assert!(loaded.answers_encrypted && loaded.quoted.is_some());

        // It is protected also when the key is gone, to be encrypted or not.
        let mut locked = loaded;
        locked.encrypt = true;
        let locked = rimu.save_draft(None, locked).unwrap();
        assert!(!rimu.core.set_pgp_secret_key(account, None));
        assert!(rimu.load_draft(locked).unwrap().answers_encrypted);
        assert!(rimu.load_draft(saved).unwrap().answers_encrypted);
        assert!(rimu.core.set_pgp_secret_key(account, Some(READER_KEY)));

        let forward = rimu.forward_draft(id).unwrap();
        assert!(forward.answers_encrypted && forward.attachments.is_empty());
        let left_out = rimu.encrypted_original(id, AnswerKind::Forward).unwrap().unwrap();
        assert_eq!(left_out.attachments[0].filename, "terms.txt");
    }
}
