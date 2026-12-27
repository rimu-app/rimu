//! OpenPGP keys made by a test, with rPGP, so that every signature on
//! them can carry the date, the hash and the lifetime a case needs.
//! Shared by the key history tests here and the core's encrypted mail
//! tests. Nothing is read from a keyring and nothing is stored.

// Each test file that includes this uses a part of it.
#![allow(dead_code)]

use std::time::Duration;

use pgp::composed::{
    ArmorOptions, DetachedSignature, KeyType, MessageBuilder, SecretKeyParamsBuilder, SignedKeyDetails,
    SignedPublicKey, SignedPublicSubKey, SignedSecretKey, SubkeyParamsBuilder,
};
use pgp::crypto::hash::HashAlgorithm;
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::{
    KeyFlags, RevocationCode, Signature, SignatureConfig, SignatureType, Subpacket, SubpacketData, UserId,
};
use pgp::ser::Serialize;
use pgp::types::{ExpirationDuration, KeyDetails, Password, SignedUser, SigningKey, Tag, Timestamp};

/// 1 January of a year, 00:00 UTC, as Unix seconds (years 1970 to 2099).
pub fn year(year: u32) -> u32 {
    let leap_days = (year - 1969) / 4;
    ((year - 1970) * 365 + leap_days) * 86_400
}

/// 1 July of a year, as Unix seconds.
pub fn mid(of: u32) -> u32 {
    year(of) + 181 * 86_400
}

/// A lifetime of some days, as a signature states it.
pub fn days(count: u64) -> ExpirationDuration {
    ExpirationDuration::try_from(Duration::from_secs(count * 86_400)).expect("a lifetime")
}

/// A secret key made in 2020 with one subkey, both able to sign, and
/// nothing signed yet: each test signs what its case needs.
pub struct Forge {
    /// The key as rPGP made it. Its own signatures are not used.
    pub secret: SignedSecretKey,
}

impl Forge {
    /// Make a key.
    ///
    /// Input: the algorithm of the primary key and the subkey. Returns
    /// the key, both parts dated 1 January 2020.
    pub fn new(key_type: KeyType) -> Self {
        let subkey = SubkeyParamsBuilder::default()
            .key_type(key_type.clone())
            .can_sign(true)
            .created_at(Timestamp::from_secs(year(2020)))
            .build()
            .expect("subkey parameters");
        let params = SecretKeyParamsBuilder::default()
            .key_type(key_type)
            .can_certify(true)
            .can_sign(true)
            .primary_user_id("Unused <unused@forge.example>".to_string())
            .created_at(Timestamp::from_secs(year(2020)))
            .subkey(subkey)
            .build()
            .expect("key parameters");
        Self { secret: params.generate(rand::thread_rng()).expect("a key") }
    }

    /// The parts every signature of this key carries.
    ///
    /// Inputs: the kind of signature, its hash, when it was made and how
    /// long it stays valid (`None` for ever). Returns the configuration
    /// with the creation time, the maker's fingerprint and the lifetime.
    fn config(
        &self,
        kind: SignatureType,
        hash: HashAlgorithm,
        made: u32,
        lifetime: Option<ExpirationDuration>,
    ) -> SignatureConfig {
        let mut config = SignatureConfig::v4(kind, self.secret.primary_key.algorithm(), hash);
        config.hashed_subpackets = vec![
            Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::from_secs(made))).expect("subpacket"),
            Subpacket::regular(SubpacketData::IssuerFingerprint(self.secret.primary_key.fingerprint()))
                .expect("subpacket"),
        ];
        if let Some(lifetime) = lifetime {
            config
                .hashed_subpackets
                .push(Subpacket::regular(SubpacketData::SignatureExpirationTime(lifetime)).expect("subpacket"));
        }
        config
    }

    /// A user id the primary key signs.
    ///
    /// Inputs: the user id's text, the hash of the certification, when
    /// it was made and how long it stays valid. The certification lets
    /// the primary key certify and sign. Returns the signed user id.
    pub fn user(&self, text: &str, hash: HashAlgorithm, made: u32, lifetime: Option<ExpirationDuration>) -> SignedUser {
        self.user_with(text, hash, made, lifetime, true)
    }

    /// A user id whose certification does not let the primary key sign
    /// mail, only certify.
    ///
    /// Inputs: the user id's text and when the certification was made.
    /// Returns the signed user id.
    pub fn user_without_signing(&self, text: &str, made: u32) -> SignedUser {
        self.user_with(text, HashAlgorithm::Sha256, made, None, false)
    }

    /// A user id the primary key signs.
    ///
    /// Inputs: the user id's text, the hash of the certification, when
    /// it was made, how long it stays valid and whether it lets the
    /// primary key sign data. Returns the signed user id.
    fn user_with(
        &self,
        text: &str,
        hash: HashAlgorithm,
        made: u32,
        lifetime: Option<ExpirationDuration>,
        signs: bool,
    ) -> SignedUser {
        let id = UserId::from_str(Default::default(), text).expect("a user id");
        let mut config = self.config(SignatureType::CertPositive, hash, made, lifetime);
        let mut flags = KeyFlags::default();
        flags.set_certify(true);
        flags.set_sign(signs);
        config.hashed_subpackets.push(Subpacket::regular(SubpacketData::KeyFlags(flags)).expect("subpacket"));
        let signature = config
            .sign_certification(
                &self.secret.primary_key,
                &self.secret.primary_key.public_key(),
                &Password::empty(),
                Tag::UserId,
                &id,
            )
            .expect("a certification");
        SignedUser::new(id, vec![signature])
    }

    /// A binding of the subkey that lets it sign.
    ///
    /// Inputs: when the binding was made and how long the binding itself
    /// stays valid. Returns it with the subkey's own back signature, made
    /// at the same time and valid for ever.
    pub fn binding(&self, made: u32, lifetime: Option<ExpirationDuration>) -> Signature {
        self.binding_with(made, lifetime, true, made, None)
    }

    /// A binding of the subkey that does not let it sign.
    ///
    /// Input: when the binding was made. Returns it; it is valid for
    /// ever and carries the subkey's back signature.
    pub fn binding_without_signing(&self, made: u32) -> Signature {
        self.binding_with(made, None, false, made, None)
    }

    /// A binding of the subkey whose back signature has dates of its own.
    ///
    /// Inputs: when the binding was made, when the subkey made its back
    /// signature and how long that one stays valid. The binding itself
    /// is valid for ever and lets the subkey sign. Returns the binding.
    pub fn binding_backed(&self, made: u32, back_made: u32, back_lifetime: Option<ExpirationDuration>) -> Signature {
        self.binding_with(made, None, true, back_made, back_lifetime)
    }

    /// A binding of the subkey.
    ///
    /// Inputs: when the binding was made, how long it stays valid,
    /// whether it lets the subkey sign, and the creation time and the
    /// lifetime of the subkey's back signature inside it. Returns the
    /// binding.
    fn binding_with(
        &self,
        made: u32,
        lifetime: Option<ExpirationDuration>,
        signs: bool,
        back_made: u32,
        back_lifetime: Option<ExpirationDuration>,
    ) -> Signature {
        let sub = &self.secret.secret_subkeys[0].key;
        let primary = self.secret.primary_key.public_key();
        let mut back = SignatureConfig::v4(SignatureType::KeyBinding, sub.algorithm(), HashAlgorithm::Sha256);
        back.hashed_subpackets = vec![
            Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::from_secs(back_made)))
                .expect("subpacket"),
            Subpacket::regular(SubpacketData::IssuerFingerprint(sub.fingerprint())).expect("subpacket"),
        ];
        if let Some(lifetime) = back_lifetime {
            back.hashed_subpackets
                .push(Subpacket::regular(SubpacketData::SignatureExpirationTime(lifetime)).expect("subpacket"));
        }
        let back = back
            .sign_primary_key_binding(sub, &sub.public_key(), &Password::empty(), &primary)
            .expect("a back signature");
        let mut config = self.config(SignatureType::SubkeyBinding, HashAlgorithm::Sha256, made, lifetime);
        let mut flags = KeyFlags::default();
        flags.set_sign(signs);
        config.hashed_subpackets.push(Subpacket::regular(SubpacketData::KeyFlags(flags)).expect("subpacket"));
        config
            .hashed_subpackets
            .push(Subpacket::regular(SubpacketData::EmbeddedSignature(Box::new(back))).expect("subpacket"));
        config
            .sign_subkey_binding(&self.secret.primary_key, &primary, &Password::empty(), &sub.public_key())
            .expect("a binding")
    }

    /// The primary key's word that the subkey is ended, for good.
    ///
    /// Input: when the revocation was made. Returns it.
    pub fn subkey_revocation(&self, made: u32) -> Signature {
        let mut config = self.config(SignatureType::SubkeyRevocation, HashAlgorithm::Sha256, made, None);
        config.hashed_subpackets.push(
            Subpacket::regular(SubpacketData::RevocationReason(RevocationCode::KeyCompromised, Default::default()))
                .expect("subpacket"),
        );
        let sub = &self.secret.secret_subkeys[0].key;
        config
            .sign_subkey_binding(
                &self.secret.primary_key,
                &self.secret.primary_key.public_key(),
                &Password::empty(),
                &sub.public_key(),
            )
            .expect("a revocation")
    }

    /// The primary key's word that a user id is no longer its own.
    ///
    /// Inputs: the user id's text and when the revocation was made.
    /// Returns it.
    pub fn user_revocation(&self, text: &str, made: u32) -> Signature {
        let id = UserId::from_str(Default::default(), text).expect("a user id");
        self.config(SignatureType::CertRevocation, HashAlgorithm::Sha256, made, None)
            .sign_certification(
                &self.secret.primary_key,
                &self.secret.primary_key.public_key(),
                &Password::empty(),
                Tag::UserId,
                &id,
            )
            .expect("a revocation")
    }

    /// The primary key's word that the whole key is ended, for good.
    ///
    /// Input: when the revocation was made. Returns it.
    pub fn key_revocation(&self, made: u32) -> Signature {
        let mut config = self.config(SignatureType::KeyRevocation, HashAlgorithm::Sha256, made, None);
        config.hashed_subpackets.push(
            Subpacket::regular(SubpacketData::RevocationReason(RevocationCode::KeyCompromised, Default::default()))
                .expect("subpacket"),
        );
        config
            .sign_key(&self.secret.primary_key, &Password::empty(), &self.secret.primary_key.public_key())
            .expect("a revocation")
    }

    /// The public key with the given user ids and subkey signatures.
    ///
    /// Inputs: the signed user ids and the signatures to put on the
    /// subkey (none leaves the subkey out). Returns the key in binary
    /// form, as it would be published.
    pub fn public(&self, users: Vec<SignedUser>, on_subkey: Vec<Signature>) -> Vec<u8> {
        self.public_with(Vec::new(), users, on_subkey)
    }

    /// The public key with revocations of the key itself.
    ///
    /// Inputs: the key's revocations, then as [`Forge::public`]. Returns
    /// the key in binary form.
    pub fn public_with(
        &self,
        revocations: Vec<Signature>,
        users: Vec<SignedUser>,
        on_subkey: Vec<Signature>,
    ) -> Vec<u8> {
        let details = SignedKeyDetails::new(revocations, Vec::new(), users, Vec::new());
        let sub = SignedPublicSubKey::new(self.secret.secret_subkeys[0].key.public_key().clone(), on_subkey);
        SignedPublicKey::new(self.secret.primary_key.public_key().clone(), details, vec![sub])
            .to_bytes()
            .expect("key bytes")
    }

    /// A text signed by the primary key and encrypted, in one OpenPGP
    /// message, the way mail programs sign and encrypt together.
    ///
    /// Inputs: the text and the reader's secret key file (the message is
    /// encrypted to its first subkey). The signature is dated now.
    /// Returns the armored message.
    pub fn signed_and_encrypted(&self, text: &[u8], reader: &[u8]) -> String {
        use pgp::composed::Deserializable;
        let (reader, _) = SignedSecretKey::from_reader_single(std::io::Cursor::new(reader)).expect("the reader's key");
        let to = reader.secret_subkeys[0].key.public_key();
        let mut rng = rand::thread_rng();
        let mut builder =
            MessageBuilder::from_bytes("", text.to_vec()).seipd_v1(&mut rng, SymmetricKeyAlgorithm::AES256);
        builder.sign(&self.secret.primary_key, Password::empty(), HashAlgorithm::Sha256);
        builder.encrypt_to_key(&mut rng, &to).expect("encrypting");
        builder.to_armored_string(&mut rng, ArmorOptions::default()).expect("an armored message")
    }

    /// A detached signature over some text.
    ///
    /// Inputs: whether the subkey makes it (otherwise the primary key),
    /// the text and when it was made. Returns the signature part's bytes.
    pub fn signature(&self, by_subkey: bool, content: &[u8], made: u32) -> Vec<u8> {
        let sub = &self.secret.secret_subkeys[0].key;
        let config = |signer: &dyn SigningKey| -> SignatureConfig {
            let mut config = SignatureConfig::v4(SignatureType::Binary, signer.algorithm(), HashAlgorithm::Sha256);
            config.hashed_subpackets = vec![
                Subpacket::regular(SubpacketData::SignatureCreationTime(Timestamp::from_secs(made)))
                    .expect("subpacket"),
                Subpacket::regular(SubpacketData::IssuerFingerprint(signer.fingerprint())).expect("subpacket"),
            ];
            config
        };
        let signature = if by_subkey {
            config(sub).sign(sub, &Password::empty(), content)
        } else {
            config(&self.secret.primary_key).sign(&self.secret.primary_key, &Password::empty(), content)
        }
        .expect("a signature");
        DetachedSignature::new(signature).to_bytes().expect("signature bytes")
    }
}
