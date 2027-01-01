//! Encrypted mail: opening a PGP/MIME or S/MIME message with the user's
//! keys, and deciding what of it may be written to disk.
//!
//! A message is decrypted in memory, when it is read. What the store, the
//! keyword index and the vectors keep of it follows one setting, "Search
//! encrypted mail", which is off until the user turns it on: while it is
//! off they hold nothing from inside the encryption (the list shows the
//! outer subject and the words "Encrypted message"); while it is on they
//! hold what they hold of any other message. The raw message on disk stays
//! encrypted either way.
//!
//! Only a message whose top part is the encrypted one is opened (see
//! `rimu_mime::encrypted_message`), and the decrypted text is read on its
//! own, never joined with text from outside the encryption. A message that
//! was opened never loads remote content by itself, whatever rule its
//! sender has; S/MIME mail encrypted without an integrity check never
//! loads it at all, since an attacker can rewrite such a message so that
//! its own text travels in the address of an image.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use rimu_crypto::{
    certificate_info, decrypt_pgp, decrypt_smime, is_smime_encrypted, keychain_identities, KeychainUnread,
    PgpDecryption, PgpImportError, PgpKey, PgpOutcome, PgpSecretKey, SmimeDecryption, SmimeIdentity,
};
use rimu_mime::{encrypted_message, parse_message, with_body_entity, with_decrypted_entity, EncryptedMessage};
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{AccountId, MessageFile, TextSource, ENCRYPTED_PREVIEW};
use zeroize::Zeroizing;

use crate::actions::unix_now;
use crate::error::Result;
use crate::file_messages::is_file_id;
use crate::signed_mail::readable;
use crate::signer_keys::SignerKey;
use crate::Core;

/// The name the "Search encrypted mail" choice is stored under.
const SEARCH_SETTING: &str = "search-encrypted-mail";

/// How many opened messages are remembered, in memory only, so that the
/// several questions the reader asks about one message decrypt it once.
const REMEMBERED: usize = 8;

/// The body an encrypted message is read with while it cannot be opened:
/// nothing.
const EMPTY_ENTITY: &[u8] = b"Content-Type: text/plain; charset=utf-8\r\n\r\n";

/// Which kind of encryption a message uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EncryptionKind {
    /// OpenPGP (PGP/MIME).
    Pgp,
    /// S/MIME.
    Smime,
}

/// What became of opening an encrypted message.
#[derive(Debug, Clone, PartialEq, Eq)]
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
    /// Encrypted to somebody else's key: none of the user's opens it.
    NoKey {
        /// The kind of key that is missing.
        kind: EncryptionKind,
        /// The address of the account the message belongs to; empty for a
        /// message opened from a file.
        address: String,
    },
    /// Encrypted to one of the user's keys and still not readable: the
    /// message was changed or cut short. Nothing of it is shown.
    Damaged,
}

/// How far a message may go in loading remote content.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RemoteLimit {
    /// The sender's rule and the user's "load" both count.
    None,
    /// Only when the user asks for this message; no rule loads it.
    OnRequest,
    /// Never.
    Never,
}

/// An encrypted message after the attempt to open it.
#[derive(Debug, Clone)]
pub(crate) struct Opening {
    /// What the attempt came to.
    pub status: EncryptionStatus,
    /// The message to read: the outer header over the decrypted content,
    /// or over an empty text when it did not open. An S/MIME signature
    /// wrapped around the content is still on it.
    pub message: Vec<u8>,
    /// For OpenPGP mail signed and encrypted in one go: what the signature
    /// inside says, with the keys it was checked against.
    pub inner_signature: Option<(PgpOutcome, Vec<SignerKey>)>,
    /// The Unix second the first signature inside runs out at, if any
    /// of them carries an expiry.
    pub signature_expires: Option<u64>,
    /// The count of changes to the keys signatures are checked with (see
    /// [`EncryptionState::keys_changed`]) when the signature inside was
    /// checked.
    pub key_news: u64,
    /// Whether the encryption protects the content against changes.
    pub integrity: bool,
}

impl Opening {
    /// Whether this opening can still be shown as it is.
    ///
    /// Inputs: the current count of changes to the stored public keys
    /// and the current time in Unix seconds. What a signature inside the
    /// encryption says depends on the sender's stored key and on the
    /// clock: a copy of the key learned since may revoke it or be the
    /// first one Rimu has, and a signature can run out. Returns false
    /// when either happened since the signature was checked, so that the
    /// message is opened and checked again; true for an opening with no
    /// signature inside, which depends on neither.
    fn fresh(&self, key_news: u64, now: u64) -> bool {
        self.inner_signature.is_none()
            || (self.key_news == key_news && self.signature_expires.is_none_or(|expires| now < expires))
    }
}

/// One of the user's own OpenPGP keys, in the forms the app handles.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnPgpKey {
    /// The key with its secret half, unlocked, for the app to keep in the
    /// Keychain and hand back with [`Core::set_pgp_secret_key`].
    pub secret: Vec<u8>,
    /// The key's id: 16 upper-case hex characters.
    pub key_id: String,
    /// The key's fingerprint, upper-case hex.
    pub fingerprint: String,
    /// The mail addresses the key names, lower-cased.
    pub emails: Vec<String>,
    /// The public half as an ASCII-armored text file.
    pub public_armored: String,
}

impl OwnPgpKey {
    /// Describe a key.
    ///
    /// Input: the key. Returns its forms.
    fn of(key: &PgpSecretKey) -> Self {
        Self {
            secret: key.to_bytes().to_vec(),
            key_id: key.public_key().key_id(),
            fingerprint: key.public_key().fingerprint(),
            emails: key.public_key().emails().to_vec(),
            public_armored: key.public_armored(),
        }
    }
}

/// Whether an OpenPGP secret key names a mailbox in one of its user ids:
/// whether it is that mailbox's own key, as the core asks before it
/// signs with it.
///
/// Inputs: the key as the app stores it ([`OwnPgpKey::secret`]) and the
/// address, in any spelling of its domain. Returns false for bytes that
/// are not a key.
pub fn pgp_key_names_mailbox(secret: &[u8], address: &str) -> bool {
    PgpSecretKey::from_bytes(secret)
        .is_some_and(|key| key.public_key().names_mailbox(&rimu_model::mailbox_key(address)))
}

/// Make a new OpenPGP key for an account.
///
/// Inputs: the name and the address to put in the key. Returns the key
/// (see `PgpSecretKey::generate` for what kind), or `None` when the
/// address is empty or the key cannot be made. Nothing is stored: the
/// caller keeps `secret`.
pub fn generate_pgp_key(name: &str, email: &str) -> Option<OwnPgpKey> {
    PgpSecretKey::generate(name, email).map(|key| OwnPgpKey::of(&key))
}

/// Read an OpenPGP key from a key file.
///
/// Inputs: the file's bytes (binary or armored) and the passphrase, if
/// the user gave one. Returns the key, unlocked, or why not. Nothing is
/// stored: the caller keeps `secret`.
pub fn import_pgp_key(bytes: &[u8], passphrase: Option<&str>) -> std::result::Result<OwnPgpKey, PgpImportError> {
    PgpSecretKey::import(bytes, passphrase).map(|key| OwnPgpKey::of(&key))
}

/// A certificate of the user's that S/MIME mail can be opened with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnSmimeCertificate {
    /// Who issued it; may be empty.
    pub issuer: String,
    /// The end of its validity, as Unix seconds.
    pub not_after: i64,
}

/// A certificate with the use of its private key, shareable between
/// threads.
pub type SharedSmimeIdentity = Arc<dyn SmimeIdentity + Send + Sync>;

/// Whether the user's keys or certificates of one kind were read.
///
/// "None found" and "could not look" must not be mixed up when mail is to
/// be signed: the first lets a message from an address without a key go
/// unsigned, the second must not (see `outgoing_signing`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum CredentialLookup {
    /// Nobody has looked yet in this run (a command-line run never does).
    #[default]
    NotDone,
    /// They were read: what the core holds is all there is.
    Complete,
    /// Reading them failed, in whole or in part: there may be more than
    /// the core holds.
    Failed,
}

/// Keys or certificates of one kind together with how reading them went.
///
/// The two are kept under one lock and always written and read together:
/// a reader never sees the list of one lookup with the outcome of
/// another (an empty list of a refresh that failed beside the "complete"
/// of the one before it would read as "the user has none").
#[derive(Debug, Clone)]
pub(crate) struct Held<T> {
    /// What the core holds.
    pub(crate) items: Vec<T>,
    /// Whether that is all there is.
    pub(crate) lookup: CredentialLookup,
    /// The accounts the lookup read, by lower-cased address, when it
    /// went account by account (the OpenPGP keys, one store per
    /// account); `None` for a lookup that is not per account. A complete
    /// lookup with such a list is complete only while every account
    /// there is stands in it: an account added since has a store nobody
    /// has read.
    pub(crate) accounts: Option<Vec<AccountId>>,
    /// The accounts whose stored bytes were not
    /// a key (OpenPGP only). While there is one, the lookup has failed:
    /// a key was stored and is not held. Putting a key that can be read
    /// in its place, or taking the account's key away, clears it, so the
    /// failure does not outlive its repair.
    pub(crate) rejected: Vec<AccountId>,
}

impl<T> Held<T> {
    /// Note that one account's store is known now: its key was just set
    /// or taken away. Nothing to note for a lookup that is not per
    /// account.
    ///
    /// Input: the account.
    fn note_account_read(&mut self, account: AccountId) {
        if let Some(accounts) = &mut self.accounts {
            if !accounts.contains(&account) {
                accounts.push(account);
            }
        }
    }
}

impl<T> Default for Held<T> {
    /// Nothing held and nothing looked for yet.
    fn default() -> Self {
        Self { items: Vec::new(), lookup: CredentialLookup::NotDone, accounts: None, rejected: Vec::new() }
    }
}

/// The state of the OpenPGP lookup, given the accounts there are now.
///
/// Inputs: the keys with the lookup they came from, and the accounts
/// the store has. The lookup is complete when
/// the stores could be read, no account that is still here has stored
/// bytes that were not a key, and, for a lookup that went account by
/// account, it read every account there is (one added since has a store
/// nobody has read). Returns the state to decide by: failed for
/// rejected bytes, not done for an unread account.
fn lookup_for(held: &Held<(AccountId, PgpSecretKey)>, existing: &[AccountId]) -> CredentialLookup {
    match held.lookup {
        CredentialLookup::NotDone => return CredentialLookup::NotDone,
        CredentialLookup::Failed => return CredentialLookup::Failed,
        CredentialLookup::Complete => {}
    }
    if held.rejected.iter().any(|owner| existing.contains(owner)) {
        return CredentialLookup::Failed;
    }
    match &held.accounts {
        Some(read) if !existing.iter().all(|account| read.contains(account)) => CredentialLookup::NotDone,
        Some(_) | None => CredentialLookup::Complete,
    }
}

/// The keys encrypted mail is opened with and what was opened lately.
/// All of it lives in memory only.
#[derive(Default)]
pub(crate) struct EncryptionState {
    /// The user's OpenPGP keys, by the lower-cased address of the account
    /// each belongs to.
    pgp_keys: Mutex<Held<(AccountId, PgpSecretKey)>>,
    /// The user's S/MIME identities.
    smime: Mutex<Held<SharedSmimeIdentity>>,
    /// Roots trusted for the certificates of people mail is encrypted to,
    /// besides the ones this Mac trusts (tests only).
    extra_roots: Mutex<Vec<Vec<u8>>>,
    /// Whether "Search encrypted mail" is on.
    search: AtomicBool,
    /// The messages opened last, newest at the back.
    opened: Mutex<VecDeque<(DocId, Arc<Opening>)>>,
    /// How many times the stored public keys of other people changed
    /// since launch.
    key_news: AtomicU64,
    /// How many times the user's keys or the search choice changed since
    /// launch: what may be stored of an encrypted message can differ
    /// after it.
    listing_changes: AtomicU64,
}

impl EncryptionState {
    /// The state at launch.
    ///
    /// Input: whether "Search encrypted mail" was on when Rimu last ran.
    /// Returns the state with no keys yet.
    pub(crate) fn new(search: bool) -> Self {
        Self { search: AtomicBool::new(search), ..Default::default() }
    }

    /// Note that a key signatures are checked with was added, changed or
    /// taken away: a new key, a revocation, a new subkey. Signatures
    /// checked before this are checked again when their message is next
    /// read.
    pub(crate) fn keys_changed(&self) {
        self.key_news.fetch_add(1, Ordering::SeqCst);
    }

    /// Lock the OpenPGP keys with the state of their lookup.
    fn pgp(&self) -> std::sync::MutexGuard<'_, Held<(AccountId, PgpSecretKey)>> {
        self.pgp_keys.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Lock the S/MIME identities with the state of their lookup.
    fn smime(&self) -> std::sync::MutexGuard<'_, Held<SharedSmimeIdentity>> {
        self.smime.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// The roots trusted besides the ones this Mac trusts, DER.
    pub(crate) fn extra_roots(&self) -> Vec<Vec<u8>> {
        self.extra_roots.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone()
    }

    /// Note that encrypted mail may be listed differently from now on.
    fn listing_changed(&self) {
        self.listing_changes.fetch_add(1, Ordering::SeqCst);
    }

    /// How often the keys or the search choice changed. Read it before
    /// [`Core::listed`] and pass it to [`Core::relist_if_changed`] once the
    /// message is stored.
    pub(crate) fn listing_changes(&self) -> u64 {
        self.listing_changes.load(Ordering::SeqCst)
    }

    /// The user's keys changed: forget what was opened, and note that
    /// encrypted mail may be listed differently. Call it once the new keys
    /// are in place.
    fn own_keys_changed(&self) {
        self.listing_changed();
        // The user's own keys check signatures too: a message being opened
        // right now with the keys from before is not kept as current.
        self.keys_changed();
        self.opened.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clear();
    }
}

/// Read the stored "Search encrypted mail" choice.
///
/// Input: the store. Returns whether it is on; off when never set.
pub(crate) fn stored_search_setting(store: &rimu_store::Store) -> Result<bool> {
    Ok(store.setting(SEARCH_SETTING)?.as_deref() == Some("1"))
}

/// The encrypted body of a message, if its top part is one.
///
/// Input: the raw message. Returns the body for PGP/MIME and for S/MIME
/// that says it is encrypted or whose CMS object is encrypted data;
/// `None` for anything else.
fn encrypted_body(raw: &[u8]) -> Option<EncryptedMessage> {
    match encrypted_message(raw)? {
        pgp @ EncryptedMessage::Pgp { .. } => Some(pgp),
        EncryptedMessage::Smime { cms, declared } => {
            (declared || is_smime_encrypted(&cms)).then_some(EncryptedMessage::Smime { cms, declared })
        }
    }
}

/// Whether a message is encrypted.
///
/// Input: the raw message. Returns true when its top part is an encrypted
/// body (see [`encrypted_body`]).
pub(crate) fn is_encrypted(raw: &[u8]) -> bool {
    rimu_mime::is_encrypted(raw) || encrypted_body(raw).is_some()
}

impl Core {
    /// Give the core an account's OpenPGP key, or take it away.
    ///
    /// Inputs: the account and the key as [`OwnPgpKey::secret`] holds it
    /// (`None` removes the account's key). The key is kept in memory
    /// only; the app hands it over whenever it changes (at launch it
    /// hands all of them over with [`Core::set_pgp_secret_keys_of`]), and
    /// calls [`Core::relist_encrypted_mail`] afterwards when stored mail
    /// should follow. Bytes that are not a key leave the account without
    /// one and the lookup failed ([`Core::pgp_keys_lookup`]): a key was
    /// stored and the core does not have it, so "no key names this
    /// address" is not settled. That lasts until the account gets a key
    /// that can be read or its key is taken away; either settles the
    /// account, and the lookup is complete again when nothing else is
    /// unread. Returns whether the account now has a
    /// key: false after a removal and for bytes that are not a key.
    pub fn set_pgp_secret_key(&self, account: AccountId, secret: Option<&[u8]>) -> bool {
        let key = secret.and_then(PgpSecretKey::from_bytes);
        let has_key = key.is_some();
        {
            let mut held = self.encryption.pgp();
            held.items.retain(|(owner, _)| *owner != account);
            held.rejected.retain(|owner| *owner != account);
            match key {
                Some(key) => {
                    held.items.push((account, key));
                    held.note_account_read(account);
                }
                // Stored and not held: failed for as long as that is so.
                None if secret.is_some() => held.rejected.push(account),
                // Taken away on purpose: the account is known to have none.
                None => held.note_account_read(account),
            }
        }
        self.encryption.own_keys_changed();
        has_key
    }

    /// Replace every OpenPGP key the core holds, and how reading them
    /// went, in one step, for a caller whose accounts do not change
    /// while it runs (a tool, a test).
    ///
    /// Inputs: for each account that has a stored key, the account and
    /// the stored bytes, in the order to keep them; and whether every
    /// account's key store could be read (with or without a key in it).
    /// Bytes that are not a key are left out and count as a failed read,
    /// as an unreadable store does. The keys and the outcome are
    /// published together, so no reader sees the new keys with the old
    /// outcome or the other way round. Returns whether the lookup is
    /// complete: every store was read and every stored key was taken.
    pub fn set_pgp_secret_keys(&self, stored: &[(AccountId, Vec<u8>)], all_read: bool) -> bool {
        self.replace_pgp_keys(stored, all_read, None)
    }

    /// As [`Core::set_pgp_secret_keys`], for a caller that reads one key
    /// store per account and whose accounts can change while it runs:
    /// the app.
    ///
    /// Inputs: for each account that has a stored key, the account and
    /// the stored bytes; and the accounts whose store was read (with or
    /// without a key in it), an account whose store could not be read
    /// left out. Accounts are told apart by id, never by address: two
    /// accounts whose addresses differ only in the case of a letter
    /// outside ASCII are two accounts, each with its own key, its own
    /// "was read" and its own failure. The lookup is complete only for
    /// the accounts named: while the store has an account that is not
    /// among them (one whose store failed, or one added after this batch
    /// was read), [`Core::pgp_keys_lookup`] says the lookup is not done,
    /// and mail that an unread key might sign is not queued unsigned. So
    /// a batch read before an account was added cannot say "complete"
    /// for it, whenever it is published. Returns whether the lookup is
    /// complete now: every stored key was taken and every account there
    /// is was read.
    pub fn set_pgp_secret_keys_of(&self, stored: &[(AccountId, Vec<u8>)], accounts_read: &[AccountId]) -> bool {
        self.replace_pgp_keys(stored, true, Some(accounts_read.to_vec()));
        self.pgp_keys_lookup() == CredentialLookup::Complete
    }

    /// Replace the OpenPGP keys and the state of their lookup in one
    /// step.
    ///
    /// Inputs: the stored keys by account, whether every store that was
    /// asked could be read, and the accounts that were read when the
    /// lookup went account by account. Returns whether every store was
    /// read and every stored key was taken.
    fn replace_pgp_keys(
        &self,
        stored: &[(AccountId, Vec<u8>)],
        all_read: bool,
        accounts: Option<Vec<AccountId>>,
    ) -> bool {
        let mut complete = all_read;
        let mut rejected: Vec<AccountId> = Vec::new();
        let mut items = Vec::with_capacity(stored.len());
        for (account, secret) in stored {
            match PgpSecretKey::from_bytes(secret) {
                Some(key) => {
                    items.retain(|(owner, _): &(AccountId, PgpSecretKey)| owner != account);
                    items.push((*account, key));
                }
                None => {
                    complete = false;
                    rejected.push(*account);
                }
            }
        }
        // Whether the stores could be read; a key that was read and
        // rejected is kept apart, by account, so that it can be repaired.
        let lookup = if all_read { CredentialLookup::Complete } else { CredentialLookup::Failed };
        *self.encryption.pgp() = Held { items, lookup, accounts, rejected };
        self.encryption.own_keys_changed();
        complete
    }

    /// The OpenPGP key the core holds for an account.
    ///
    /// Input: the account. Returns the key's forms, or `None` when the
    /// account has none.
    pub fn pgp_secret_key(&self, account: AccountId) -> Option<OwnPgpKey> {
        let held = self.encryption.pgp();
        held.items.iter().find(|(owner, _)| *owner == account).map(|(_, key)| OwnPgpKey::of(key))
    }

    /// An account's OpenPGP key with its secret half, locked with a
    /// passphrase, for the user to keep or to take to another program.
    ///
    /// Inputs: the account and the passphrase, used exactly as given.
    /// Returns the armored text, or `None` when the account has no key, the
    /// passphrase is empty or the key cannot be locked.
    pub fn export_pgp_secret_key(&self, account: AccountId, passphrase: &str) -> Option<Zeroizing<String>> {
        let held = self.encryption.pgp();
        held.items.iter().find(|(owner, _)| *owner == account).and_then(|(_, key)| key.export_armored(passphrase))
    }

    /// The user's OpenPGP keys with the account each belongs to, and
    /// whether they are all there is, read together.
    ///
    /// Returns pairs of the account and its key, in the order the keys
    /// were handed over, with the state of the lookup they came from.
    pub(crate) fn pgp_credentials(&self) -> Held<(AccountId, PgpSecretKey)> {
        let mut held = self.encryption.pgp().clone();
        // The accounts there are now. Without them nothing can be
        // decided: no key is offered and the lookup is not done.
        let Ok(accounts) = self.store().accounts() else {
            held.items.clear();
            held.lookup = CredentialLookup::NotDone;
            return held;
        };
        let existing: Vec<AccountId> = accounts.iter().map(|account| account.id).collect();
        // A key signs only for as long as its account is here: the key
        // of an account that was removed is not the user's to sign with
        // from another account (it stays where the app keeps it, for the
        // day the account is added again).
        held.items.retain(|(owner, _)| existing.contains(owner));
        held.lookup = lookup_for(&held, &existing);
        held
    }

    /// Forget an account's OpenPGP key and that its store was read: the
    /// account was removed. Added again, it is another account (a new
    /// id) and is read anew.
    ///
    /// Input: the account.
    pub(crate) fn forget_pgp_account(&self, account: AccountId) {
        {
            let mut held = self.encryption.pgp();
            held.items.retain(|(owner, _)| *owner != account);
            held.rejected.retain(|owner| *owner != account);
            if let Some(accounts) = &mut held.accounts {
                accounts.retain(|owner| *owner != account);
            }
        }
        self.encryption.own_keys_changed();
    }

    /// Tell the core how reading the user's stored OpenPGP keys went.
    ///
    /// Input: true when every account's key store was read (whether or
    /// not it held a key), false when reading any of them failed. Until
    /// then, and after a failure, the core does not take "no key for this
    /// address" as settled. The app uses [`Core::set_pgp_secret_keys`],
    /// which sets the keys and this in one step; this is for a caller
    /// that hands keys over one by one.
    pub fn set_pgp_keys_read(&self, complete: bool) {
        let state = if complete { CredentialLookup::Complete } else { CredentialLookup::Failed };
        let mut held = self.encryption.pgp();
        held.lookup = state;
        held.accounts = None;
    }

    /// Whether the user's OpenPGP keys were read: all of them, for every
    /// account there is now (see [`Core::set_pgp_secret_keys_of`]).
    pub fn pgp_keys_lookup(&self) -> CredentialLookup {
        self.pgp_credentials().lookup
    }

    /// Whether the user's S/MIME identities were read.
    pub fn smime_identities_lookup(&self) -> CredentialLookup {
        self.encryption.smime().lookup
    }

    /// The S/MIME identities mail is opened with.
    pub fn smime_identities(&self) -> Vec<SharedSmimeIdentity> {
        self.encryption.smime().items.clone()
    }

    /// The S/MIME identities and whether they are all there is, read
    /// together.
    pub(crate) fn smime_credentials(&self) -> Held<SharedSmimeIdentity> {
        self.encryption.smime().clone()
    }

    /// Replace the S/MIME identities mail is opened and signed with.
    ///
    /// Input: the identities, taken as all the user has (the lookup is
    /// complete). Tests pass their own; the app calls
    /// [`Core::load_keychain_identities`].
    pub fn set_smime_identities(&self, identities: Vec<SharedSmimeIdentity>) {
        self.set_smime_identities_read(identities, true);
    }

    /// Replace the S/MIME identities and note how reading them went, in
    /// one step.
    ///
    /// Inputs: the identities that could be read, and whether they are
    /// all the user has: false when the search failed or an identity that
    /// may be for mail could not be read. After false, an address none of
    /// these names is not known to have no certificate.
    pub fn set_smime_identities_read(&self, identities: Vec<SharedSmimeIdentity>, complete: bool) {
        let lookup = if complete { CredentialLookup::Complete } else { CredentialLookup::Failed };
        *self.encryption.smime() = Held { items: identities, lookup, accounts: None, rejected: Vec::new() };
        self.encryption.own_keys_changed();
    }

    /// Trust some roots for the certificates of people mail is encrypted to,
    /// besides the ones this Mac trusts. For tests, whose certificates no
    /// Mac trusts.
    ///
    /// Input: the roots, DER, which replace the ones set before.
    #[doc(hidden)]
    pub fn trust_recipient_roots(&self, roots: Vec<Vec<u8>>) {
        *self.encryption.extra_roots.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = roots;
    }

    /// Read the user's S/MIME identities from the Keychain: the
    /// certificates that name a mail address and have their private key
    /// there.
    ///
    /// Reading the list asks the user nothing (using a private key later
    /// may). Call it again to pick up a certificate that was added or
    /// replaced. When the Keychain cannot be searched (always so on a
    /// system without an S/MIME backend), or an identity in it that may
    /// be for mail cannot be read, the core holds the identities that
    /// could be read and remembers that the lookup failed
    /// ([`Core::smime_identities_lookup`]), so mail that should be signed
    /// is not taken to have no certificate. Returns how many identities
    /// with a mail address were read.
    pub fn load_keychain_identities(&self) -> usize {
        match keychain_identities() {
            Ok(found) => {
                let complete = found.complete;
                let identities: Vec<SharedSmimeIdentity> =
                    found.identities.into_iter().map(|identity| Arc::new(identity) as SharedSmimeIdentity).collect();
                let count = identities.len();
                self.set_smime_identities_read(identities, complete);
                count
            }
            Err(KeychainUnread) => {
                self.set_smime_identities_read(Vec::new(), false);
                0
            }
        }
    }

    /// The certificate S/MIME mail to an address is opened with.
    ///
    /// Input: the address. Returns the certificate that names it and is
    /// valid longest, or `None` when no identity names the address.
    pub fn smime_certificate(&self, email: &str) -> Option<OwnSmimeCertificate> {
        let email = rimu_model::mailbox_key(email);
        let held = self.encryption.smime();
        held.items
            .iter()
            .filter(|identity| identity.mail_addresses().contains(&email))
            .filter_map(|identity| certificate_info(identity.certificate()))
            .max_by_key(|info| info.not_after)
            .map(|info| OwnSmimeCertificate { issuer: info.issuer, not_after: info.not_after })
    }

    /// Whether "Search encrypted mail" is on.
    pub fn search_encrypted_mail(&self) -> bool {
        self.encryption.search.load(Ordering::SeqCst)
    }

    /// Whether the store has "Search encrypted mail" as on.
    ///
    /// [`Core::set_search_encrypted_mail`] turns the search off a moment
    /// before that is stored, and lists can show what was inside until it is.
    /// Returns an error if the store cannot be read.
    pub fn stored_search_encrypted_mail(&self) -> Result<bool> {
        stored_search_setting(self.store())
    }

    /// Turn "Search encrypted mail" on or off.
    ///
    /// Input: the new choice. It is stored, and stored mail follows at
    /// once (see [`Core::relist_encrypted_mail`]): turned on, the
    /// encrypted messages that open are listed and queued for the index
    /// by what is inside; turned off, what was kept of them is replaced
    /// and removed from the index, the vectors and the system's search
    /// (at the app's next pass over it). Turned off, no search finds an
    /// encrypted message by what the indexes hold of it from the moment the
    /// choice is stored, also when the program ends then or an index cannot
    /// be written (see `stale_index`), and no list shows what a row may have
    /// from inside (`Store::withheld_messages`): shortly after an upgrade that
    /// can be any mail, of which the newest is looked at before this returns.
    /// Returns how many messages changed.
    pub fn set_search_encrypted_mail(&self, on: bool) -> Result<usize> {
        if on {
            self.store().set_setting(SEARCH_SETTING, "1")?;
            self.encryption.search.store(true, Ordering::SeqCst);
        } else {
            // First, so that nothing read from here on has the inside of a
            // message: what was read before is noted by the next step.
            let before = self.encryption.search.swap(false, Ordering::SeqCst);
            if let Err(error) = self.store().set_setting_against_encrypted_text(SEARCH_SETTING, "0") {
                self.encryption.search.store(before, Ordering::SeqCst);
                return Err(error.into());
            }
        }
        self.encryption.listing_changed();
        let changed = self.relist_encrypted_mail()?;
        self.look_at_newest_withheld()?;
        Ok(changed)
    }

    /// Bring what is stored of every encrypted message in line with the
    /// keys and the search choice of the moment.
    ///
    /// Call it after the keys changed. Each message marked as encrypted is
    /// looked at again; where its row should say something else (it opens
    /// now and may be searched, or it no longer may), the row is replaced,
    /// the message leaves the keyword index and the vectors, and it waits
    /// for [`Core::index_pending`]. The system's search drops its entry too
    /// ([`Core::system_search_removed`]) and is given the message again.
    /// Indexing is held off meanwhile, so no message is indexed in a form
    /// that is being replaced. A pass that was cut short is finished by the
    /// next one, and an index that cannot be written now is put right by the
    /// next indexing. Returns how many messages changed.
    pub fn relist_encrypted_mail(&self) -> Result<usize> {
        let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut changed = 0;
        for id in self.store().encrypted_messages()? {
            if self.relist_encrypted_message(id)? {
                changed += 1;
            }
        }
        self.remove_replaced_text();
        Ok(changed)
    }

    /// The step of [`Core::relist_encrypted_mail`] for one message; the
    /// caller holds `index_gate`.
    ///
    /// Input: the message. One that was purged meanwhile is passed over. One
    /// whose file cannot be read now loses what its row may say of its
    /// inside ([`Core::withhold_unreadable`]). Returns whether its row said something else.
    fn relist_encrypted_message(&self, id: DocId) -> Result<bool> {
        let raw = match self.store().message_file(id) {
            Ok(MessageFile::Read(raw)) => raw,
            Ok(MessageFile::Purged) => return Ok(false),
            Ok(MessageFile::Unreadable) => return self.withhold_unreadable(id),
            Err(error) => {
                tracing::warn!(%error, "cannot read an encrypted message to list it again");
                return self.withhold_unreadable(id);
            }
        };
        let Some((parsed, source)) = self.listed_from(&raw, &rimu_mime::no_extract) else { return Ok(false) };
        Ok(self.store().relist_message(id, &parsed, source)?)
    }

    /// Take what the row of an encrypted message may say of its inside away
    /// without reading the message.
    ///
    /// Input: the message. Its subject goes with the preview: which of the
    /// two subjects the row has cannot be told. What is left stands in for the
    /// outer header until that can be read ([`TextSource::StandIn`]): the
    /// message is listed again once it was downloaded anew or at a later look,
    /// and the rules wait for that. Nothing changes while "Search
    /// encrypted mail" is on, or when the store recorded that the row says
    /// only the outside. Returns whether the row changed.
    fn withhold_unreadable(&self, id: DocId) -> Result<bool> {
        if self.search_encrypted_mail() || self.store().says_only_the_outside(id)? {
            return Ok(false);
        }
        let outside = ParsedMessage { preview: ENCRYPTED_PREVIEW.to_string(), ..ParsedMessage::default() };
        Ok(self.store().relist_message(id, &outside, TextSource::StandIn)?)
    }

    /// Take what was replaced out of the search indexes; the caller holds
    /// `index_gate`. A failure is logged: no search uses it any more, and the
    /// next indexing tries again.
    pub(crate) fn remove_replaced_text(&self) {
        if let Err(error) = self.remove_stale_entries() {
            tracing::warn!(%error, "the old text of encrypted messages is still in a search index");
        }
    }

    /// Look again at an encrypted message that was just stored, when the
    /// keys or the search choice changed after it was read for its row: the
    /// pass over stored mail that followed the change did not know the
    /// message yet.
    ///
    /// Inputs: the message, stored and marked as encrypted, and
    /// [`EncryptionState::listing_changes`] from before it was read. A
    /// change after the last look has its own pass still ahead, which finds
    /// the message. Returns an error when the row cannot be
    /// written.
    pub(crate) fn relist_if_changed(&self, id: DocId, mut seen: u64) -> Result<()> {
        loop {
            let changes = self.encryption.listing_changes();
            if changes == seen {
                return Ok(());
            }
            seen = changes;
            let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            if self.relist_encrypted_message(id)? {
                self.remove_replaced_text();
            }
        }
    }

    /// A message as the store and the index may hold it.
    ///
    /// Inputs: the raw message and the attachment text extractor. A
    /// message that is not encrypted is parsed as it is read (an S/MIME
    /// signature wrapped around it taken off). An encrypted one is parsed
    /// by what is inside when "Search encrypted mail" is on and it opens;
    /// otherwise by its outer header alone, with [`ENCRYPTED_PREVIEW`] for
    /// a preview and no body or attachments. Returns the parsed message,
    /// or `None` for bytes that are not a message.
    pub(crate) fn listed(&self, raw: &[u8], extract: rimu_mime::Extractor<'_>) -> Option<ParsedMessage> {
        self.listed_from(raw, extract).map(|(parsed, _)| parsed)
    }

    /// [`Core::listed`], with where the text is from, which the store keeps
    /// with it.
    ///
    /// Inputs: as [`Core::listed`]. Returns the parsed message and the source.
    pub(crate) fn listed_from(
        &self,
        raw: &[u8],
        extract: rimu_mime::Extractor<'_>,
    ) -> Option<(ParsedMessage, TextSource)> {
        if let Some(readable) = self.keepable(raw.to_vec()) {
            let source = if is_encrypted(raw) { TextSource::Inside } else { TextSource::Plain };
            return Some((parse_message(&readable, extract)?, source));
        }
        let mut parsed = parse_message(raw, &rimu_mime::no_extract)?;
        parsed.body_text = String::new();
        parsed.preview = ENCRYPTED_PREVIEW.to_string();
        parsed.has_html = false;
        parsed.attachments = Vec::new();
        Some((parsed, TextSource::Outside))
    }

    /// The readable form of a message whose content the store and the index
    /// may hold.
    ///
    /// Input: the raw message. Returns it as it is read (an S/MIME signature
    /// wrapped around it taken off), an encrypted one decrypted when "Search
    /// encrypted mail" is on and it opens; `None` for any other encrypted
    /// message, of which nothing inside may be kept.
    pub(crate) fn keepable(&self, raw: Vec<u8>) -> Option<Vec<u8>> {
        if !is_encrypted(&raw) {
            return Some(readable(raw));
        }
        if !self.search_encrypted_mail() {
            return None;
        }
        let opening = self.open_raw(&raw)?;
        match opening.status {
            EncryptionStatus::OpenedPgp { .. } | EncryptionStatus::OpenedSmime { .. } => {
                Some(readable(opening.message))
            }
            EncryptionStatus::NoKey { .. } | EncryptionStatus::Damaged => None,
        }
    }

    /// Try to open an encrypted message with the user's keys.
    ///
    /// Input: the raw message. Returns `None` for a message that is not
    /// encrypted, otherwise what came of it; a missing key is reported
    /// without the account's address, which the caller knows.
    pub(crate) fn open_raw(&self, raw: &[u8]) -> Option<Opening> {
        let closed = |status: EncryptionStatus| Opening {
            status,
            message: with_body_entity(raw, EMPTY_ENTITY),
            inner_signature: None,
            signature_expires: None,
            key_news: 0,
            integrity: true,
        };
        match encrypted_body(raw)? {
            EncryptedMessage::Pgp { data } => {
                let keys: Vec<PgpSecretKey> = {
                    let held = self.encryption.pgp();
                    held.items.iter().map(|(_, key)| key.clone()).collect()
                };
                // The public keys a signature inside was checked against,
                // kept for deciding whose they are.
                let consulted: Mutex<Vec<SignerKey>> = Mutex::new(Vec::new());
                let signer_keys = |ids: &[String]| -> Vec<PgpKey> {
                    let known = self.signer_keys(ids).unwrap_or_default();
                    let keys = known.iter().map(|known| known.key.clone()).collect();
                    *consulted.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = known;
                    keys
                };
                // Read before the keys are looked up: a key that changes
                // meanwhile makes this opening stale, not silently current.
                let key_news = self.encryption.key_news.load(Ordering::SeqCst);
                Some(match decrypt_pgp(&data, &keys, &signer_keys, unix_now().max(0) as u64) {
                    PgpDecryption::Opened(opened) => Opening {
                        status: EncryptionStatus::OpenedPgp { key_id: opened.key_id },
                        message: with_decrypted_entity(raw, &opened.content),
                        inner_signature: opened.signature.map(|outcome| {
                            (outcome, consulted.into_inner().unwrap_or_else(|poisoned| poisoned.into_inner()))
                        }),
                        signature_expires: opened.signature_expires,
                        key_news,
                        integrity: true,
                    },
                    PgpDecryption::NoKey => {
                        closed(EncryptionStatus::NoKey { kind: EncryptionKind::Pgp, address: String::new() })
                    }
                    PgpDecryption::Damaged => closed(EncryptionStatus::Damaged),
                })
            }
            EncryptedMessage::Smime { cms, .. } => {
                let identities: Vec<SharedSmimeIdentity> = self.encryption.smime().items.clone();
                let borrowed: Vec<&dyn SmimeIdentity> =
                    identities.iter().map(|identity| identity.as_ref() as &dyn SmimeIdentity).collect();
                match decrypt_smime(&cms, &borrowed) {
                    SmimeDecryption::Opened(opened) => Some(Opening {
                        status: EncryptionStatus::OpenedSmime {
                            issuer: certificate_info(&opened.certificate).map(|info| info.issuer).unwrap_or_default(),
                        },
                        message: with_decrypted_entity(raw, &opened.content),
                        inner_signature: None,
                        signature_expires: None,
                        key_news: 0,
                        integrity: opened.authenticated,
                    }),
                    SmimeDecryption::NoKey => {
                        Some(closed(EncryptionStatus::NoKey { kind: EncryptionKind::Smime, address: String::new() }))
                    }
                    SmimeDecryption::Damaged => Some(closed(EncryptionStatus::Damaged)),
                    SmimeDecryption::NotEncrypted => None,
                }
            }
        }
    }

    /// An encrypted message after the attempt to open it, for the reader.
    ///
    /// Inputs: the id of a stored or file message and its raw bytes.
    /// Returns `None` for a message that is not encrypted. The sender's
    /// `Autocrypt` key is learned first, so a signature inside can be
    /// checked with it. The result is remembered for a while, in memory,
    /// and used again while it is fresh (see [`Opening::fresh`]).
    pub(crate) fn opening(&self, doc_id: DocId, raw: &[u8]) -> Result<Option<Arc<Opening>>> {
        if !is_encrypted(raw) {
            return Ok(None);
        }
        {
            let opened = self.encryption.opened.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            let key_news = self.encryption.key_news.load(Ordering::SeqCst);
            if let Some((_, found)) = opened.iter().find(|(id, _)| *id == doc_id) {
                if found.fresh(key_news, unix_now().max(0) as u64) {
                    return Ok(Some(Arc::clone(found)));
                }
            }
        }
        self.learn_sender_key(doc_id, raw)?;
        let Some(mut opening) = self.open_raw(raw) else { return Ok(None) };
        if let EncryptionStatus::NoKey { address, .. } = &mut opening.status {
            if !is_file_id(doc_id) {
                *address = self.store().account(self.store().message_account(doc_id)?)?.email;
            }
        }
        let opening = Arc::new(opening);
        let mut opened = self.encryption.opened.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        opened.retain(|(id, _)| *id != doc_id);
        if opened.len() >= REMEMBERED {
            opened.pop_front();
        }
        opened.push_back((doc_id, Arc::clone(&opening)));
        Ok(Some(opening))
    }

    /// What became of opening an encrypted message.
    ///
    /// Input: the id of a stored or file message. Returns `None` for a
    /// message that is not encrypted, otherwise the status; the not-found
    /// error as [`Core::raw_message`].
    pub fn encryption_status(&self, doc_id: DocId) -> Result<Option<EncryptionStatus>> {
        let raw = self.raw_message(doc_id)?;
        Ok(self.opening(doc_id, &raw)?.map(|opening| opening.status.clone()))
    }

    /// How far a message may go in loading remote content because of how
    /// it was encrypted.
    ///
    /// Input: the id of a stored or file message. Returns no limit for
    /// mail that is not encrypted (or did not open: it shows nothing).
    pub(crate) fn remote_limit(&self, doc_id: DocId) -> Result<RemoteLimit> {
        let raw = self.raw_message(doc_id)?;
        Ok(match self.opening(doc_id, &raw)? {
            None => RemoteLimit::None,
            Some(opening) => match (&opening.status, opening.integrity) {
                (EncryptionStatus::OpenedPgp { .. } | EncryptionStatus::OpenedSmime { .. }, true) => {
                    RemoteLimit::OnRequest
                }
                (EncryptionStatus::OpenedPgp { .. } | EncryptionStatus::OpenedSmime { .. }, false) => {
                    RemoteLimit::Never
                }
                (EncryptionStatus::NoKey { .. } | EncryptionStatus::Damaged, _) => RemoteLimit::None,
            },
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An opening with a signature inside that held when it was checked.
    ///
    /// Inputs: the key change count at the check and when the signature
    /// runs out. Returns the opening.
    fn signed(key_news: u64, signature_expires: Option<u64>) -> Opening {
        Opening {
            status: EncryptionStatus::OpenedPgp { key_id: String::new() },
            message: Vec::new(),
            inner_signature: Some((PgpOutcome::Invalid, Vec::new())),
            signature_expires,
            key_news,
            integrity: true,
        }
    }

    #[test]
    fn an_opening_with_a_signature_is_kept_until_a_key_changes_or_the_signature_runs_out() {
        assert!(signed(3, None).fresh(3, 1_000));
        assert!(!signed(3, None).fresh(4, 1_000), "a stored key changed");
        assert!(signed(3, Some(1_001)).fresh(3, 1_000));
        assert!(!signed(3, Some(1_000)).fresh(3, 1_000), "the signature ran out while remembered");
        // Nothing inside to go stale.
        let unsigned = Opening { inner_signature: None, ..signed(3, Some(10)) };
        assert!(unsigned.fresh(9, 1_000));
    }
}
