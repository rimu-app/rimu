//! Signed mail across the bridge: what the signature on an open message
//! says, for the mark next to the sender. (A "signature" here is the
//! cryptographic one, OpenPGP or S/MIME; the text people put under their
//! mail is `SignatureChoices`.)

use crate::{Result, Rimu};

/// Where the OpenPGP key that checked a signature came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PgpKeyOrigin {
    /// An `Autocrypt` header of the sender's own mail.
    SenderMail,
    /// A key file the user added for the sender.
    File,
    /// The user's own key, held for one of their accounts.
    OwnKey,
}

/// What became of a key file added for a sender.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SenderKeyImport {
    /// Signatures of the sender's mail are checked with the key now.
    Added,
    /// The file is not an OpenPGP public key that names anybody.
    NotAKey,
    /// The key does not name the sender's address; nothing was kept.
    OtherAddress,
}

impl From<rimu_core::SenderKeyImport> for SenderKeyImport {
    /// Convert the core's value.
    fn from(import: rimu_core::SenderKeyImport) -> Self {
        match import {
            rimu_core::SenderKeyImport::Added => Self::Added,
            rimu_core::SenderKeyImport::NotAKey => Self::NotAKey,
            rimu_core::SenderKeyImport::OtherAddress => Self::OtherAddress,
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Check a sender's OpenPGP signatures with a key from a file.
    ///
    /// Inputs: the file's bytes (one public key, binary or armored) and
    /// the sender's address, as `SigningStatus::NoKey` gives it. The key
    /// is kept for that address when it names it. Returns what became of
    /// the file; read the message's details again after `Added`.
    pub fn add_sender_pgp_key(&self, bytes: Vec<u8>, address: String) -> Result<SenderKeyImport> {
        Ok(self.core.add_sender_key(&bytes, &address)?.into())
    }
}

impl From<rimu_core::PgpKeyOrigin> for PgpKeyOrigin {
    /// Convert the core's value.
    fn from(origin: rimu_core::PgpKeyOrigin) -> Self {
        match origin {
            rimu_core::PgpKeyOrigin::SenderMail => Self::SenderMail,
            rimu_core::PgpKeyOrigin::File => Self::File,
            rimu_core::PgpKeyOrigin::OwnKey => Self::OwnKey,
        }
    }
}

/// Why an OpenPGP signature was not relied on, when a missing key is not
/// the reason.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SigningUnchecked {
    /// The signature part holds nothing that can be read as a signature.
    Unreadable,
    /// The signature is made with a hash too weak to rely on.
    WeakHash,
    /// The signature is dated more than a day ahead of this Mac's clock.
    FutureDate,
    /// The signature carries its own expiry, which has passed.
    Expired,
    /// The copy of the sender's key holds nothing as old as the message
    /// that says what the key was allowed to do then.
    NoKeyHistory,
    /// The sender's key was not good when the message was signed.
    KeyNotGood,
}

impl From<rimu_core::SigningUnchecked> for SigningUnchecked {
    /// Convert the core's value.
    fn from(reason: rimu_core::SigningUnchecked) -> Self {
        match reason {
            rimu_core::SigningUnchecked::Unreadable => Self::Unreadable,
            rimu_core::SigningUnchecked::WeakHash => Self::WeakHash,
            rimu_core::SigningUnchecked::FutureDate => Self::FutureDate,
            rimu_core::SigningUnchecked::Expired => Self::Expired,
            rimu_core::SigningUnchecked::NoKeyHistory => Self::NoKeyHistory,
            rimu_core::SigningUnchecked::KeyNotGood => Self::KeyNotGood,
        }
    }
}

/// What the signature on a message says.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SigningStatus {
    /// S/MIME: the signature holds, and the certificate names the sender
    /// and chains to a root this Mac trusts.
    SmimeValid {
        /// The sender's address.
        signer: String,
        /// Who issued the certificate.
        issuer: String,
        /// The end of the certificate's validity, Unix seconds.
        valid_until: i64,
    },
    /// OpenPGP: the signature holds and the key names the sender.
    PgpValid {
        /// The sender's address.
        signer: String,
        /// The key's key id: 16 upper-case hex characters.
        key_id: String,
        /// Where Rimu got the key.
        key_from: PgpKeyOrigin,
    },
    /// The message was changed after it was signed.
    Invalid,
    /// The signature holds, by a key or certificate that does not name the
    /// sender.
    OtherAddress {
        /// Who signed.
        signer: String,
        /// The message's `From` address.
        from: String,
    },
    /// S/MIME: the certificate is not trusted on this Mac.
    Untrusted {
        /// Who issued the certificate.
        issuer: String,
    },
    /// S/MIME: the certificate has expired.
    Expired {
        /// When it expired, Unix seconds.
        expired: i64,
    },
    /// OpenPGP: there is no key of the sender that made the signature, so
    /// nothing was checked.
    NoKey {
        /// The message's `From` address.
        from: String,
    },
    /// OpenPGP: the signature was not relied on for another reason than a
    /// missing key.
    NotChecked {
        /// The reason.
        reason: SigningUnchecked,
    },
}

impl From<rimu_core::SigningStatus> for SigningStatus {
    /// Convert the core's value.
    fn from(status: rimu_core::SigningStatus) -> Self {
        match status {
            rimu_core::SigningStatus::SmimeValid { signer, issuer, valid_until } => {
                Self::SmimeValid { signer, issuer, valid_until }
            }
            rimu_core::SigningStatus::PgpValid { signer, key_id, key_from } => {
                Self::PgpValid { signer, key_id, key_from: key_from.into() }
            }
            rimu_core::SigningStatus::Invalid => Self::Invalid,
            rimu_core::SigningStatus::OtherAddress { signer, from } => Self::OtherAddress { signer, from },
            rimu_core::SigningStatus::Untrusted { issuer } => Self::Untrusted { issuer },
            rimu_core::SigningStatus::Expired { expired } => Self::Expired { expired },
            rimu_core::SigningStatus::NoKey { from } => Self::NoKey { from },
            rimu_core::SigningStatus::NotChecked { reason } => Self::NotChecked { reason: reason.into() },
        }
    }
}
