//! Encrypting outgoing mail across the bridge: whose keys a message would
//! be encrypted to, the words for what is wrong with one, and taking the
//! user's own key to another program. Why a queued message was not sent is
//! in the outbox entry's error text, which starts with
//! [`rimu_core::COULD_NOT_ENCRYPT`].

use rimu_store::AccountId;

use crate::encrypted_mail::EncryptionKind;
use crate::signed_mail::PgpKeyOrigin;
use crate::{Result, Rimu};

/// Why mail cannot be encrypted to a person.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RecipientKeyProblem {
    /// There is no key or certificate for the address.
    NoKey,
    /// It has expired.
    Expired,
    /// There is one and it cannot be used: revoked, not made for
    /// encrypting, no longer for this address or of an unsupported kind.
    Unusable,
    /// There is a certificate that this Mac does not trust.
    NotTrusted,
}

impl From<rimu_core::RecipientKeyProblem> for RecipientKeyProblem {
    /// Convert the core's value.
    fn from(problem: rimu_core::RecipientKeyProblem) -> Self {
        match problem {
            rimu_core::RecipientKeyProblem::NoKey => Self::NoKey,
            rimu_core::RecipientKeyProblem::Expired => Self::Expired,
            rimu_core::RecipientKeyProblem::Unusable => Self::Unusable,
            rimu_core::RecipientKeyProblem::NotTrusted => Self::NotTrusted,
        }
    }
}

impl From<RecipientKeyProblem> for rimu_core::RecipientKeyProblem {
    /// Convert to the core's value.
    fn from(problem: RecipientKeyProblem) -> Self {
        match problem {
            RecipientKeyProblem::NoKey => Self::NoKey,
            RecipientKeyProblem::Expired => Self::Expired,
            RecipientKeyProblem::Unusable => Self::Unusable,
            RecipientKeyProblem::NotTrusted => Self::NotTrusted,
        }
    }
}

/// The key a person's mail is encrypted to, or why there is none.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RecipientKeyState {
    /// An OpenPGP key.
    Pgp {
        /// The primary key's fingerprint, upper-case hex.
        fingerprint: String,
        /// Where Rimu got the key.
        origin: PgpKeyOrigin,
        /// The date of the mail that announced it last, or when its file
        /// was added, Unix seconds; `None` for the user's own key.
        since: Option<i64>,
        /// Whether it is another key than this person had before.
        is_new: bool,
    },
    /// An S/MIME certificate.
    Smime {
        /// Who issued it.
        issuer: String,
        /// The end of its validity, Unix seconds.
        valid_until: i64,
        /// When mail first brought it, Unix seconds; `None` for the user's
        /// own certificate.
        since: Option<i64>,
    },
    /// None that can be used.
    Missing {
        /// What is wrong.
        problem: RecipientKeyProblem,
    },
}

impl From<std::result::Result<rimu_core::RecipientKey, rimu_core::RecipientKeyProblem>> for RecipientKeyState {
    /// Convert the core's value.
    fn from(key: std::result::Result<rimu_core::RecipientKey, rimu_core::RecipientKeyProblem>) -> Self {
        match key {
            Ok(rimu_core::RecipientKey::Pgp { fingerprint, origin, since, is_new }) => {
                Self::Pgp { fingerprint, origin: origin.into(), since, is_new }
            }
            Ok(rimu_core::RecipientKey::Smime { issuer, valid_until, since }) => {
                Self::Smime { issuer, valid_until, since }
            }
            Err(problem) => Self::Missing { problem: problem.into() },
        }
    }
}

/// What is known for writing to one address.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RecipientCheck {
    /// The address as it was asked about.
    pub address: String,
    /// The key its mail is encrypted to, or why there is none.
    pub key: RecipientKeyState,
}

/// Whether a message can go encrypted, and to which keys.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EncryptionCheck {
    /// The kind it would be encrypted with.
    pub kind: EncryptionKind,
    /// What is wrong with the sender's own key or certificate, if anything.
    pub own_problem: Option<RecipientKeyProblem>,
    /// The people asked about, each address once, in order.
    pub recipients: Vec<RecipientCheck>,
}

impl From<rimu_core::EncryptionCheck> for EncryptionCheck {
    /// Convert the core's value.
    fn from(check: rimu_core::EncryptionCheck) -> Self {
        let recipients = check
            .recipients
            .into_iter()
            .map(|person| RecipientCheck { address: person.address, key: person.key.into() })
            .collect();
        Self { kind: check.kind.into(), own_problem: check.own_problem.map(Into::into), recipients }
    }
}

/// What is wrong with a person's key, in the words the Outbox uses too.
///
/// Inputs: what the person is called, the problem and the kind of key.
/// Returns the words without a full stop ("No key for Anna Petrova").
#[uniffi::export]
pub fn recipient_key_problem_text(name: String, problem: RecipientKeyProblem, kind: EncryptionKind) -> String {
    rimu_core::EncryptionFailure::Recipient { name, problem: problem.into(), kind: kind.into() }.reason()
}

/// What is wrong with the user's own key, in the words the Outbox uses too.
///
/// Inputs: the problem and the kind of key. Returns the words without a
/// full stop ("PGP key expired").
#[uniffi::export]
pub fn own_key_problem_text(problem: RecipientKeyProblem, kind: EncryptionKind) -> String {
    rimu_core::EncryptionFailure::OwnKey { problem: problem.into(), kind: kind.into() }.reason()
}

#[uniffi::export]
impl Rimu {
    /// Whether a message can go encrypted, and to which keys: what the lock
    /// after `From` shows.
    ///
    /// Inputs: the account, the chosen sending address (`None` for the
    /// account's default) and the addresses in To and Cc. Returns `None`
    /// when the sending address has neither an OpenPGP key nor an S/MIME
    /// certificate: then there is no lock.
    pub fn check_encryption(
        &self,
        account_id: i64,
        from: Option<String>,
        to: Vec<String>,
    ) -> Result<Option<EncryptionCheck>> {
        let check = self.core.check_encryption(AccountId(account_id), from.as_deref(), &to)?;
        Ok(check.map(EncryptionCheck::from))
    }

    /// An account's OpenPGP key with its secret half, locked with a
    /// passphrase, as a text file for another program.
    ///
    /// Inputs: the account and the passphrase, used exactly as given.
    /// Returns the armored key, or `None` when the account has no key, the
    /// passphrase is empty or the key cannot be locked.
    pub fn export_pgp_secret_key(&self, account_id: i64, passphrase: String) -> Option<String> {
        self.core.export_pgp_secret_key(AccountId(account_id), &passphrase).map(|armored| armored.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::encrypted_mail::PgpImport;

    /// A core with one account that has an OpenPGP key.
    ///
    /// Input: the folder to keep it in. Returns the bridge and the account's id.
    fn rimu_with_key(dir: &std::path::Path) -> (std::sync::Arc<Rimu>, i64) {
        let rimu = Rimu::open(dir.to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("me@example.com", "Me").unwrap().0;
        let key = rimu.generate_pgp_key("Me".into(), "me@example.com".into()).unwrap();
        assert!(rimu.set_pgp_secret_key(account, Some(key.secret)));
        (rimu, account)
    }

    #[test]
    fn the_lock_shows_only_for_a_sender_with_a_key_and_names_who_has_none() {
        let dir = tempfile::tempdir().unwrap();
        let (rimu, account) = rimu_with_key(dir.path());
        let people = vec!["anna@petrova.example".to_string(), "me@example.com".to_string()];
        let check = rimu.check_encryption(account, None, people).unwrap().unwrap();
        assert_eq!((check.kind, check.own_problem), (EncryptionKind::Pgp, None));
        assert_eq!(check.recipients[0].key, RecipientKeyState::Missing { problem: RecipientKeyProblem::NoKey });
        assert!(matches!(
            check.recipients[1].key,
            RecipientKeyState::Pgp { origin: PgpKeyOrigin::OwnKey, since: None, is_new: false, .. }
        ));
        rimu.set_pgp_secret_key(account, None);
        assert_eq!(rimu.check_encryption(account, None, Vec::new()).unwrap(), None);
    }

    #[test]
    fn a_secret_key_leaves_only_locked_with_the_passphrase() {
        let dir = tempfile::tempdir().unwrap();
        let (rimu, account) = rimu_with_key(dir.path());
        assert_eq!(rimu.export_pgp_secret_key(account, String::new()), None);
        let armored = rimu.export_pgp_secret_key(account, "made up".into()).unwrap();
        assert!(armored.starts_with("-----BEGIN PGP PRIVATE KEY BLOCK-----"));
        let read = |passphrase: Option<&str>| {
            rimu.import_pgp_key(armored.clone().into_bytes(), passphrase.map(str::to_string))
        };
        assert_eq!(read(None), PgpImport::NeedsPassphrase);
        assert_eq!(read(Some("another")), PgpImport::WrongPassphrase);
        assert!(matches!(read(Some("made up")), PgpImport::Imported { .. }));
        rimu.set_pgp_secret_key(account, None);
        assert_eq!(rimu.export_pgp_secret_key(account, "made up".into()), None);
    }

    #[test]
    fn a_draft_keeps_its_lock() {
        let dir = tempfile::tempdir().unwrap();
        let (rimu, account) = rimu_with_key(dir.path());
        let mut draft = crate::DraftInfo {
            account_id: account,
            from_address: None,
            to: vec!["anna@petrova.example".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Hello".into(),
            markdown: "Hello".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: Vec::new(),
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: true,
            may_hold_original: false,
        };
        let saved = rimu.save_draft(None, draft.clone()).unwrap();
        assert!(rimu.load_draft(saved).unwrap().encrypt);
        draft.encrypt = false;
        rimu.save_draft(Some(saved), draft).unwrap();
        assert!(!rimu.load_draft(saved).unwrap().encrypt);
    }

    #[test]
    fn problems_are_said_in_the_words_of_the_outbox() {
        let anna = |problem, kind| recipient_key_problem_text("Anna".into(), problem, kind);
        assert_eq!(anna(RecipientKeyProblem::NoKey, EncryptionKind::Pgp), "No key for Anna");
        assert_eq!(anna(RecipientKeyProblem::Expired, EncryptionKind::Smime), "Anna’s certificate has expired");
        assert_eq!(own_key_problem_text(RecipientKeyProblem::NoKey, EncryptionKind::Pgp), "PGP key missing");
    }
}
