//! The key each person's mail is encrypted to, and what the editor says
//! about it before a message is sent.
//!
//! A key belongs to an address when the address announced it or the user
//! added it for the address from a file, and the key itself names that
//! mailbox at the moment. A key from a file is the user's own choice and
//! goes before the ones learned from mail; of several of a kind the one
//! announced last counts. The user's own keys need no announcement.

use rimu_crypto::{certificate_info, check_smime_recipient, opens_smime, PgpKey, PgpSecretKey, SmimeUnusable};
use rimu_model::mailbox_key;
use rimu_store::{AccountId, PgpKeySource, RecipientPgpKey, StoredCertificate};

use crate::actions::unix_now;
use crate::encrypted_mail::EncryptionKind;
use crate::error::Result;
use crate::signed_mail::PgpKeyOrigin;
use crate::Core;

/// Why mail cannot be encrypted to a person.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RecipientKeyProblem {
    /// No key or certificate is known for the address.
    NoKey,
    /// The person's key or certificate has expired.
    Expired,
    /// There is one and it cannot be used: revoked, not made for
    /// encrypting, no longer for this address or of an unsupported kind.
    Unusable,
    /// There is a certificate that this Mac does not trust.
    NotTrusted,
}

impl RecipientKeyProblem {
    /// Every problem, for iteration in tests.
    pub const ALL: [RecipientKeyProblem; 4] = [
        RecipientKeyProblem::NoKey,
        RecipientKeyProblem::Expired,
        RecipientKeyProblem::Unusable,
        RecipientKeyProblem::NotTrusted,
    ];
}

/// The key or certificate a person's mail is encrypted to, as the editor
/// shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecipientKey {
    /// An OpenPGP key.
    Pgp {
        /// The primary key's fingerprint, upper-case hex.
        fingerprint: String,
        /// Where Rimu got the key.
        origin: PgpKeyOrigin,
        /// The date of the mail that announced it last, or when its file
        /// was added, Unix seconds; `None` for the user's own key.
        since: Option<i64>,
        /// Whether it is another key than this person's mail was encrypted
        /// to before, or than an earlier mail of theirs announced.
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
}

/// What is known for writing to one address.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecipientCheck {
    /// The address as it was asked about.
    pub address: String,
    /// The key its mail is encrypted to, or why there is none.
    pub key: std::result::Result<RecipientKey, RecipientKeyProblem>,
}

/// Whether a message can go encrypted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncryptionCheck {
    /// The kind it would be encrypted with.
    pub kind: EncryptionKind,
    /// What is wrong with the sender's own key or certificate, if anything.
    pub own_problem: Option<RecipientKeyProblem>,
    /// The people asked about, each address once, in order.
    pub recipients: Vec<RecipientCheck>,
}

impl EncryptionCheck {
    /// Whether everyone has a key and the sender's own can be used.
    pub fn covers_everyone(&self) -> bool {
        self.own_problem.is_none() && self.recipients.iter().all(|person| person.key.is_ok())
    }

    /// How many people have no key, the sender counted first of all.
    fn missing(&self) -> (bool, usize) {
        (self.own_problem.is_some(), self.recipients.iter().filter(|person| person.key.is_err()).count())
    }
}

/// An OpenPGP key chosen for a recipient.
#[derive(Debug, Clone)]
pub(crate) struct ChosenPgpKey {
    /// The key.
    pub(crate) key: PgpKey,
    /// What the editor shows of it.
    pub(crate) shown: RecipientKey,
}

/// The user's own OpenPGP key chosen for an address of theirs.
#[derive(Debug, Clone)]
pub(crate) struct OwnKeyChoice {
    /// The key with its secret half, to sign with.
    pub(crate) secret: PgpSecretKey,
    /// The public key, with what copies that arrived by mail add to it.
    pub(crate) public: PgpKey,
}

/// An S/MIME certificate chosen for a recipient.
#[derive(Debug, Clone)]
pub(crate) struct ChosenCertificate {
    /// The certificate, DER.
    pub(crate) certificate: Vec<u8>,
    /// What the editor shows of it.
    pub(crate) shown: RecipientKey,
}

/// Unix seconds as OpenPGP has them; a time out of its range is its end.
pub(crate) fn pgp_time(now: i64) -> u32 {
    u32::try_from(now.max(0)).unwrap_or(u32::MAX)
}

/// The order the stored keys of an address are tried in.
///
/// Input: the keys, the newest announcement first. Returns the ones from a
/// file first, otherwise in the same order.
fn by_preference(stored: &[RecipientPgpKey]) -> impl Iterator<Item = &RecipientPgpKey> {
    let from = |source: PgpKeySource| stored.iter().filter(move |key| key.source == source);
    from(PgpKeySource::File).chain(from(PgpKeySource::Autocrypt))
}

/// Whether the key chosen for an address is a change the user should see.
///
/// Inputs: the chosen key and all stored for the address. A key the user
/// added from a file is the user's own doing. Otherwise, once mail was
/// encrypted to the address, any other key than the last one used is new;
/// before that, one that took the place of a key announced or added
/// earlier is.
fn is_new_key(chosen: &RecipientPgpKey, stored: &[RecipientPgpKey]) -> bool {
    match chosen.source {
        PgpKeySource::File => return false,
        PgpKeySource::Autocrypt => {}
    }
    let last_used = stored.iter().filter(|key| key.encrypted_at.is_some()).max_by_key(|key| key.encrypted_at);
    match last_used {
        Some(last) => last.fingerprint != chosen.fingerprint,
        None => stored.iter().any(|key| key.fingerprint != chosen.fingerprint),
    }
}

/// Choose the OpenPGP key for an address among the stored ones.
///
/// Inputs: the mailbox ([`mailbox_key`]), its stored keys with the newest
/// announcement first, and the current time, Unix seconds. Returns the
/// first in the order of preference that names the mailbox and can be
/// encrypted to now, or why none can: the problem of the most preferred.
fn choose_pgp(
    mailbox: &str,
    stored: &[RecipientPgpKey],
    now: i64,
) -> std::result::Result<ChosenPgpKey, RecipientKeyProblem> {
    let at = pgp_time(now);
    let mut problem = None;
    for candidate in by_preference(stored) {
        let Some(key) = PgpKey::from_bytes_unnamed(&candidate.key) else {
            problem.get_or_insert(RecipientKeyProblem::Unusable);
            continue;
        };
        if key.names_mailbox_at(mailbox, at) && key.can_encrypt_at(at) {
            let origin = match candidate.source {
                PgpKeySource::Autocrypt => PgpKeyOrigin::SenderMail,
                PgpKeySource::File => PgpKeyOrigin::File,
            };
            let shown = RecipientKey::Pgp {
                fingerprint: candidate.fingerprint.clone(),
                origin,
                since: Some(candidate.announced_at),
                is_new: is_new_key(candidate, stored),
            };
            return Ok(ChosenPgpKey { key, shown });
        }
        problem.get_or_insert(if key.encryption_expired_at(at) {
            RecipientKeyProblem::Expired
        } else {
            RecipientKeyProblem::Unusable
        });
    }
    Err(problem.unwrap_or(RecipientKeyProblem::NoKey))
}

/// What an unusable certificate means for the person writing.
fn problem_of(unusable: SmimeUnusable) -> RecipientKeyProblem {
    match unusable {
        SmimeUnusable::Expired => RecipientKeyProblem::Expired,
        SmimeUnusable::NotTrusted => RecipientKeyProblem::NotTrusted,
        SmimeUnusable::NotACertificate
        | SmimeUnusable::NotYetValid
        | SmimeUnusable::NotForEncrypting
        | SmimeUnusable::UnsupportedKey => RecipientKeyProblem::Unusable,
    }
}

/// Choose the certificate for an address among the stored ones.
///
/// Inputs: the mailbox ([`mailbox_key`]), its stored certificates with the
/// one valid longest first, roots to trust besides the Mac's and the current
/// time, Unix seconds. Returns the first that names the mailbox and can be
/// encrypted to now, or why none can: the problem of the first.
fn choose_certificate(
    mailbox: &str,
    stored: Vec<StoredCertificate>,
    extra_roots: &[Vec<u8>],
    now: i64,
) -> std::result::Result<ChosenCertificate, RecipientKeyProblem> {
    let mut problem = None;
    for StoredCertificate { certificate, intermediates } in stored {
        let Some(info) = certificate_info(&certificate) else {
            problem.get_or_insert(RecipientKeyProblem::Unusable);
            continue;
        };
        if !info.emails.iter().any(|email| mailbox_key(email) == mailbox) {
            problem.get_or_insert(RecipientKeyProblem::Unusable);
            continue;
        }
        match check_smime_recipient(&certificate, &intermediates, extra_roots, now) {
            Ok(()) => {
                let shown = RecipientKey::Smime { issuer: info.issuer, valid_until: info.not_after, since: None };
                return Ok(ChosenCertificate { certificate, shown });
            }
            Err(unusable) => {
                problem.get_or_insert(problem_of(unusable));
            }
        }
    }
    Err(problem.unwrap_or(RecipientKeyProblem::NoKey))
}

impl Core {
    /// The user's own certificate that mail to an address of theirs is
    /// encrypted to.
    ///
    /// Inputs: the mailbox ([`mailbox_key`]) and the current time, Unix
    /// seconds. Whether this Mac trusts the certificate does not matter for
    /// the user's own. One whose mail Rimu cannot open is not used: the user
    /// could not read the copy in Sent. Returns the one valid longest, DER,
    /// or why none can be used.
    pub(crate) fn own_certificate_for(
        &self,
        mailbox: &str,
        now: i64,
    ) -> std::result::Result<Vec<u8>, RecipientKeyProblem> {
        let held = self.smime_credentials();
        let mut own: Vec<_> = held
            .items
            .iter()
            .filter(|identity| identity.mail_addresses().iter().any(|email| email == mailbox))
            .filter_map(|identity| certificate_info(identity.certificate()).map(|info| (info.not_after, identity)))
            .collect();
        own.sort_by_key(|(not_after, _)| std::cmp::Reverse(*not_after));
        let mut problem = None;
        for (_, identity) in own {
            let certificate = identity.certificate();
            match check_smime_recipient(certificate, &[], &[], now) {
                Ok(()) | Err(SmimeUnusable::NotTrusted) if opens_smime(certificate) => return Ok(certificate.to_vec()),
                Ok(()) | Err(SmimeUnusable::NotTrusted) => problem.get_or_insert(RecipientKeyProblem::Unusable),
                Err(unusable) => problem.get_or_insert(problem_of(unusable)),
            };
        }
        Err(problem.unwrap_or(RecipientKeyProblem::NoKey))
    }

    /// The certificate an address's mail is encrypted to.
    ///
    /// Inputs: the address and the current time, Unix seconds. An address of
    /// the user's gets the user's own when it can be used. Returns the
    /// certificate, or why there is none.
    pub(crate) fn certificate_for(
        &self,
        address: &str,
        now: i64,
    ) -> Result<std::result::Result<ChosenCertificate, RecipientKeyProblem>> {
        let mailbox = mailbox_key(address);
        if let Ok(certificate) = self.own_certificate_for(&mailbox, now) {
            let info = certificate_info(&certificate);
            let shown = RecipientKey::Smime {
                issuer: info.as_ref().map(|info| info.issuer.clone()).unwrap_or_default(),
                valid_until: info.map_or(0, |info| info.not_after),
                since: None,
            };
            return Ok(Ok(ChosenCertificate { certificate, shown }));
        }
        let stored = self.store().smime_certificates(address)?;
        let mut chosen = choose_certificate(&mailbox, stored, &self.encryption.extra_roots(), now);
        if let Ok(ChosenCertificate { certificate, shown: RecipientKey::Smime { since, .. } }) = &mut chosen {
            *since = self.store().smime_certificate_first_seen(address, certificate)?;
        }
        Ok(chosen)
    }

    /// The user's own OpenPGP key that mail to an address of theirs is
    /// encrypted to.
    ///
    /// Inputs: the account whose key goes first (`None` for no
    /// preference), the mailbox ([`mailbox_key`]) and the current time,
    /// Unix seconds. What a copy that arrived by mail adds (a revocation, a
    /// later end) counts too. Returns the key with its secret half, or why
    /// none can be used.
    pub(crate) fn own_pgp_key_for(
        &self,
        owner: Option<AccountId>,
        mailbox: &str,
        now: i64,
    ) -> Result<std::result::Result<OwnKeyChoice, RecipientKeyProblem>> {
        let held = self.pgp_credentials();
        let (own, others): (Vec<_>, Vec<_>) = held.items.iter().partition(|(account, _)| Some(*account) == owner);
        let at = pgp_time(now);
        let mut problem = None;
        for (_, secret) in own.into_iter().chain(others) {
            let public = secret.public_key();
            if !public.names_mailbox(mailbox) {
                continue;
            }
            let known = self.signer_keys(&public.key_ids())?;
            let Some(known) = known.into_iter().find(|known| known.key.fingerprint() == public.fingerprint()) else {
                problem.get_or_insert(RecipientKeyProblem::Unusable);
                continue;
            };
            if known.key.names_mailbox_at(mailbox, at) && known.key.can_encrypt_at(at) {
                return Ok(Ok(OwnKeyChoice { secret: secret.clone(), public: known.key }));
            }
            problem.get_or_insert(if known.key.encryption_expired_at(at) {
                RecipientKeyProblem::Expired
            } else {
                RecipientKeyProblem::Unusable
            });
        }
        Ok(Err(problem.unwrap_or(RecipientKeyProblem::NoKey)))
    }

    /// The OpenPGP key an address's mail is encrypted to.
    ///
    /// Inputs: the address and the current time, Unix seconds. An address
    /// of the user's gets the user's own key when it can be used. Returns
    /// the key, or why there is none.
    pub(crate) fn pgp_key_for(
        &self,
        address: &str,
        now: i64,
    ) -> Result<std::result::Result<ChosenPgpKey, RecipientKeyProblem>> {
        let mailbox = mailbox_key(address);
        let own = self.own_pgp_key_for(None, &mailbox, now)?;
        if let Ok(OwnKeyChoice { public: key, .. }) = own {
            let shown = RecipientKey::Pgp {
                fingerprint: key.fingerprint(),
                origin: PgpKeyOrigin::OwnKey,
                since: None,
                is_new: false,
            };
            return Ok(Ok(ChosenPgpKey { key, shown }));
        }
        Ok(choose_pgp(&mailbox, &self.store().pgp_keys_for(address)?, now))
    }

    /// Whether a message can go encrypted, and to which keys: what the lock
    /// in the editor shows.
    ///
    /// Inputs: the account, the chosen sending address (`None` for the
    /// account's default) and the addresses in To and Cc. Returns `None`
    /// when the sending address has neither an OpenPGP key nor an S/MIME
    /// certificate: such mail cannot be encrypted at all and there is no
    /// lock. Of two kinds the one that covers everyone is used; when both
    /// do, or neither does as well as the other, the one the account signs
    /// with, else OpenPGP.
    pub fn check_encryption(
        &self,
        account: AccountId,
        from: Option<&str>,
        to: &[String],
    ) -> Result<Option<EncryptionCheck>> {
        let sender = self.store().sender_for(account, from)?.email;
        self.check_encryption_from(account, &sender, to, unix_now())
    }

    /// As [`Core::check_encryption`], from a sending address that is
    /// resolved already and at a given time, Unix seconds.
    pub(crate) fn check_encryption_from(
        &self,
        account: AccountId,
        sender: &str,
        to: &[String],
        now: i64,
    ) -> Result<Option<EncryptionCheck>> {
        let mut people: Vec<&String> = Vec::new();
        for address in to {
            if !people.iter().any(|known| mailbox_key(known) == mailbox_key(address)) {
                people.push(address);
            }
        }
        let kinds = match self.store().sign_outgoing(account)? {
            Some(rimu_store::OutgoingSigning::Smime) => [EncryptionKind::Smime, EncryptionKind::Pgp],
            Some(rimu_store::OutgoingSigning::Pgp) | None => [EncryptionKind::Pgp, EncryptionKind::Smime],
        };
        let mut best: Option<EncryptionCheck> = None;
        for kind in kinds {
            let Some(check) = self.check_kind(kind, account, sender, &people, now)? else { continue };
            if best.as_ref().is_none_or(|best| check.missing() < best.missing()) {
                best = Some(check);
            }
        }
        Ok(best)
    }

    /// [`Core::check_encryption_from`] for one kind of encryption. Returns
    /// `None` when the sender has nothing of that kind.
    fn check_kind(
        &self,
        kind: EncryptionKind,
        account: AccountId,
        sender: &str,
        people: &[&String],
        now: i64,
    ) -> Result<Option<EncryptionCheck>> {
        let own_problem = match kind {
            EncryptionKind::Pgp => self.own_pgp_key_for(Some(account), &mailbox_key(sender), now)?.err(),
            EncryptionKind::Smime => self.own_certificate_for(&mailbox_key(sender), now).err(),
        };
        if own_problem == Some(RecipientKeyProblem::NoKey) {
            return Ok(None);
        }
        let mut recipients = Vec::with_capacity(people.len());
        for address in people {
            let key = match kind {
                EncryptionKind::Pgp => self.pgp_key_for(address, now)?.map(|chosen| chosen.shown),
                EncryptionKind::Smime => self.certificate_for(address, now)?.map(|chosen| chosen.shown),
            };
            recipients.push(RecipientCheck { address: address.to_string(), key });
        }
        Ok(Some(EncryptionCheck { kind, own_problem, recipients }))
    }
}
