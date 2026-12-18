//! Signed mail across the bridge: what the signature on an open message
//! says, for the mark next to the sender. (A "signature" here is the
//! cryptographic one, OpenPGP or S/MIME; the text people put under their
//! mail is `SignatureChoices`.)

/// Where the OpenPGP key that checked a signature came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PgpKeyOrigin {
    /// An `Autocrypt` header of the sender's own mail.
    SenderMail,
}

impl From<rimu_core::PgpKeyOrigin> for PgpKeyOrigin {
    /// Convert the core's value.
    fn from(origin: rimu_core::PgpKeyOrigin) -> Self {
        match origin {
            rimu_core::PgpKeyOrigin::SenderMail => Self::SenderMail,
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
    /// OpenPGP: there is no usable key of the sender, so nothing was
    /// checked.
    NoKey {
        /// The message's `From` address.
        from: String,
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
        }
    }
}
