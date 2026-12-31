//! Opening encrypted S/MIME mail (CMS enveloped data, RFC 5652, and
//! authenticated enveloped data, RFC 5083).
//!
//! The message key is wrapped once per recipient with that recipient's
//! RSA key; unwrapping it is the one step that needs a private key, and it
//! is left to an [`SmimeIdentity`] (on the Mac, an identity in the
//! Keychain, whose private key never leaves it). Everything else is done
//! here: finding the recipient entry for a certificate and decrypting the
//! content with AES (CBC or GCM) or, for mail from old programs, triple
//! DES.
//!
//! Only AES-GCM content is protected against changes. CBC content has no
//! integrity check at all in this format: a changed message usually still
//! decrypts, to partly different text. That is how the EFAIL attacks work,
//! and what stops them is on the reading side: a decrypted message is
//! never joined with other text and never fetches anything.

use aes::cipher::block_padding::Pkcs7;
use aes::cipher::{BlockModeDecrypt, KeyIvInit};
use aes_gcm::aead::consts::U12;
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes128Gcm, Aes256Gcm, AesGcm, Nonce};
use x509_cert::der::{Decode, Encode};
use x509_cert::Certificate;
use zeroize::Zeroizing;

use crate::ber::{self, Element, INTEGER, OBJECT_IDENTIFIER, OCTET_STRING, SEQUENCE, SET};

/// The largest CMS object read, in bytes.
const MAX_CMS_BYTES: usize = 64 * 1024 * 1024;

/// The most recipient entries looked at in one message.
const MAX_RECIPIENTS: usize = 256;

/// `id-envelopedData`, 1.2.840.113549.1.7.3.
pub(crate) const ENVELOPED_DATA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x03];
/// `id-ct-authEnvelopedData`, 1.2.840.113549.1.9.16.1.23.
const AUTH_ENVELOPED_DATA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x10, 0x01, 0x17];
/// `rsaEncryption` (PKCS #1 version 1.5 padding), 1.2.840.113549.1.1.1.
pub(crate) const RSA_PKCS1: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];
/// `id-RSAES-OAEP`, 1.2.840.113549.1.1.7.
const RSA_OAEP: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x07];
/// `id-mgf1`, 1.2.840.113549.1.1.8.
const MGF1: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x08];
/// SHA-1, 1.3.14.3.2.26.
const SHA1: &[u8] = &[0x2B, 0x0E, 0x03, 0x02, 0x1A];
/// SHA-256, SHA-384 and SHA-512: 2.16.840.1.101.3.4.2.1 to .3.
const SHA256: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01];
const SHA384: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02];
const SHA512: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03];
/// AES in CBC mode with 128, 192 and 256 bit keys: 2.16.840.1.101.3.4.1.2, .22, .42.
const AES128_CBC: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x02];
const AES192_CBC: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x16];
pub(crate) const AES256_CBC: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A];
/// AES in GCM mode with 128, 192 and 256 bit keys: 2.16.840.1.101.3.4.1.6, .26, .46.
const AES128_GCM: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x06];
const AES192_GCM: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x1A];
const AES256_GCM: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2E];
/// Triple DES in CBC mode, 1.2.840.113549.3.7.
const DES_EDE3_CBC: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x03, 0x07];
/// The subject key identifier extension, 2.5.29.14.
const SUBJECT_KEY_IDENTIFIER: &str = "2.5.29.14";

/// How a message key was wrapped with the recipient's RSA key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyWrap {
    /// PKCS #1 version 1.5 padding, what most mail still uses.
    Pkcs1,
    /// OAEP with SHA-1 for the hash and the mask.
    OaepSha1,
    /// OAEP with SHA-256 for both.
    OaepSha256,
    /// OAEP with SHA-384 for both.
    OaepSha384,
    /// OAEP with SHA-512 for both.
    OaepSha512,
}

/// A certificate of the user's together with the use of its private key.
pub trait SmimeIdentity {
    /// The certificate, DER.
    fn certificate(&self) -> &[u8];

    /// The mail addresses the identity is for, each in the form mailboxes
    /// are compared by ([`rimu_model::mailbox_key`]).
    ///
    /// Returns the addresses its certificate names as this crate reads
    /// them ([`crate::certificate_info`]), which is what an identity that
    /// does not override this says. An identity from the Keychain
    /// overrides it with the list made when it was found, which also
    /// holds addresses only the system could read from the certificate;
    /// whoever decides by address asks here, not the certificate, so
    /// such an address is not lost on the way.
    fn mail_addresses(&self) -> Vec<String> {
        crate::certificate_info(self.certificate()).map(|info| info.emails).unwrap_or_default()
    }

    /// Unwrap a message key with the certificate's private key.
    ///
    /// Inputs: how the key was wrapped and the wrapped bytes. Returns the
    /// message key, or `None` when the private key does not open it (or
    /// may not be used).
    fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>>;

    /// Sign content with the certificate's private key, for outgoing
    /// mail.
    ///
    /// Input: the bytes to sign (the MIME entity that becomes the first
    /// part of a `multipart/signed` message, with CRLF line ends). Returns
    /// a CMS signed-data object (DER) that carries the certificate and
    /// not the content, made with SHA-256, or `None` when the private key
    /// cannot be used: it is gone, the user refused, or this identity
    /// cannot sign at all (which is what an identity that does not
    /// override this says).
    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        None
    }
}

/// An encrypted S/MIME body, opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmimeOpened {
    /// The content: a MIME entity with its own header.
    pub content: Vec<u8>,
    /// The certificate of the user's that opened it, DER.
    pub certificate: Vec<u8>,
    /// Whether the encryption protects the content against changes:
    /// true for AES-GCM, false for the CBC ciphers, which decrypt a
    /// changed message to changed text without noticing.
    pub authenticated: bool,
}

/// What opening an encrypted S/MIME body came to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SmimeDecryption {
    /// One of the identities opened it.
    Opened(SmimeOpened),
    /// It is encrypted, and to none of the identities given (or only in a
    /// way this build cannot unwrap: a key agreed with elliptic curves, a
    /// passphrase).
    NoKey,
    /// It is encrypted to one of the identities and does not open: the
    /// key does not unwrap, the content does not decrypt, or (AES-GCM) it
    /// was changed. Nothing of it is handed out.
    Damaged,
    /// The bytes are not CMS encrypted data (signed data, for one).
    NotEncrypted,
}

/// One recipient entry of an encrypted message: whose key wraps the
/// message key, how, and the wrapped key.
struct Recipient<'a> {
    /// The recipient's certificate, named by issuer and serial number or
    /// by its key identifier.
    id: RecipientId<'a>,
    /// How the key was wrapped; `None` for a way this build does not know.
    wrap: Option<KeyWrap>,
    /// The wrapped message key.
    wrapped: &'a [u8],
}

/// How a recipient entry names the certificate it is for.
enum RecipientId<'a> {
    /// The certificate's issuer (a DER name) and serial number (the
    /// integer's bytes).
    IssuerAndSerial(&'a [u8], &'a [u8]),
    /// The certificate's subject key identifier.
    KeyIdentifier(&'a [u8]),
}

/// How the content of a message is encrypted.
enum ContentCipher<'a> {
    /// AES in CBC mode; the initialization vector.
    AesCbc(&'a [u8]),
    /// Triple DES in CBC mode; the initialization vector.
    TripleDesCbc(&'a [u8]),
    /// AES in GCM mode; the nonce.
    AesGcm(&'a [u8]),
}

/// An encrypted CMS object, taken apart.
struct Enveloped<'a> {
    /// The recipient entries that wrap the key with RSA.
    recipients: Vec<Recipient<'a>>,
    /// How the content is encrypted.
    cipher: ContentCipher<'a>,
    /// The encrypted content.
    content: Vec<u8>,
    /// For authenticated data: the authentication tag and the attributes
    /// it covers besides the content, re-tagged as RFC 5083 says.
    authentication: Option<(Vec<u8>, Vec<u8>)>,
}

/// Why a CMS object could not be taken apart.
enum Unreadable {
    /// It is well-formed and is something other than encrypted data.
    NotEncrypted,
    /// It is not CMS, or encrypted data this build cannot read.
    Malformed,
}

/// The two members of an `AlgorithmIdentifier`.
///
/// Input: the sequence. Returns the object identifier's bytes and the
/// parameters element if there is one, or `None` for anything else.
fn algorithm<'a>(element: &Element<'a>) -> Option<(&'a [u8], Option<Element<'a>>)> {
    if !element.is(SEQUENCE) {
        return None;
    }
    let children = element.children()?;
    let oid = children.first().filter(|oid| oid.is(OBJECT_IDENTIFIER))?;
    Some((oid.content, children.get(1).copied()))
}

/// How a `KeyEncryptionAlgorithmIdentifier` wraps the message key.
///
/// Input: the sequence. Returns the way, or `None` for one this build
/// cannot unwrap: not RSA, or OAEP with a label, with a hash it does not
/// know, or with a different hash for the mask.
fn key_wrap(element: &Element<'_>) -> Option<KeyWrap> {
    let (oid, parameters) = algorithm(element)?;
    if oid == RSA_PKCS1 {
        return Some(KeyWrap::Pkcs1);
    }
    if oid != RSA_OAEP {
        return None;
    }
    // RSAES-OAEP-params: [0] hash, [1] mask generation, [2] label; each
    // optional, the first two defaulting to SHA-1.
    let (mut hash, mut mask_hash) = (SHA1, SHA1);
    if let Some(parameters) = parameters.filter(|parameters| parameters.is(SEQUENCE)) {
        for field in parameters.children()? {
            let inner = field.children()?.into_iter().next()?;
            match (field.class, field.number) {
                (ber::CONTEXT, 0) => hash = algorithm(&inner)?.0,
                (ber::CONTEXT, 1) => {
                    let (mgf, mgf_hash) = algorithm(&inner)?;
                    if mgf != MGF1 {
                        return None;
                    }
                    mask_hash = algorithm(&mgf_hash?)?.0;
                }
                // A label, or a field this build does not know.
                _ => return None,
            }
        }
    }
    if hash != mask_hash {
        return None;
    }
    match hash {
        hash if hash == SHA1 => Some(KeyWrap::OaepSha1),
        hash if hash == SHA256 => Some(KeyWrap::OaepSha256),
        hash if hash == SHA384 => Some(KeyWrap::OaepSha384),
        hash if hash == SHA512 => Some(KeyWrap::OaepSha512),
        // Another hash: not one the Keychain unwraps with.
        _ => None,
    }
}

/// Read one member of the `RecipientInfos` set.
///
/// Input: the element. Returns the entry for a key wrapped with RSA
/// (`KeyTransRecipientInfo`), or `None` for the other kinds (key
/// agreement, a shared key, a passphrase) and for an entry that is not
/// well-formed.
fn recipient<'a>(element: &Element<'a>) -> Option<Recipient<'a>> {
    if !element.is(SEQUENCE) {
        return None;
    }
    let fields = element.children()?;
    let [_version, id, wrap, wrapped] = fields.as_slice() else { return None };
    let id = if id.is(SEQUENCE) {
        let parts = id.children()?;
        let [issuer, serial] = parts.as_slice() else { return None };
        if !issuer.is(SEQUENCE) || !serial.is(INTEGER) {
            return None;
        }
        RecipientId::IssuerAndSerial(issuer.raw, serial.content)
    } else if id.is_context(0) && !id.constructed {
        RecipientId::KeyIdentifier(id.content)
    } else {
        return None;
    };
    if !wrapped.is(OCTET_STRING) || wrapped.constructed {
        return None;
    }
    Some(Recipient { id, wrap: key_wrap(wrap), wrapped: wrapped.content })
}

/// Take an encrypted CMS object apart.
///
/// Input: the object, BER or DER. Returns its parts, or why not.
fn enveloped(cms: &[u8]) -> Result<Enveloped<'_>, Unreadable> {
    let malformed = || Unreadable::Malformed;
    let (info, _) = ber::read(cms).ok_or_else(malformed)?;
    let info = info.children().filter(|_| info.is(SEQUENCE)).ok_or_else(malformed)?;
    let [content_type, wrapper] = info.as_slice() else { return Err(malformed()) };
    if !content_type.is(OBJECT_IDENTIFIER) || !wrapper.is_context(0) {
        return Err(malformed());
    }
    let authenticated = match content_type.content {
        oid if oid == ENVELOPED_DATA => false,
        oid if oid == AUTH_ENVELOPED_DATA => true,
        // Signed data, plain data, compressed data: well-formed, not ours.
        _ => return Err(Unreadable::NotEncrypted),
    };
    let body = wrapper.children().and_then(|children| children.into_iter().next()).ok_or_else(malformed)?;
    let mut fields = body.children().filter(|_| body.is(SEQUENCE)).ok_or_else(malformed)?.into_iter().peekable();
    fields.next().filter(|version| version.is(INTEGER)).ok_or_else(malformed)?;
    // OriginatorInfo, optional: certificates the sender put in.
    fields.next_if(|field| field.is_context(0));
    let recipients = fields.next().filter(|set| set.is(SET)).and_then(|set| set.children()).ok_or_else(malformed)?;
    let recipients: Vec<Recipient<'_>> = recipients.iter().take(MAX_RECIPIENTS).filter_map(recipient).collect();
    let content_info =
        fields.next().filter(|info| info.is(SEQUENCE)).and_then(|info| info.children()).ok_or_else(malformed)?;
    let [_inner_type, cipher, encrypted] = content_info.as_slice() else { return Err(malformed()) };
    let (cipher_oid, parameters) = algorithm(cipher).ok_or_else(malformed)?;
    let parameters = parameters.ok_or_else(malformed)?;
    let cipher = match cipher_oid {
        oid if oid == AES128_CBC || oid == AES192_CBC || oid == AES256_CBC => ContentCipher::AesCbc(
            Some(parameters).filter(|iv| iv.is(OCTET_STRING) && !iv.constructed).ok_or_else(malformed)?.content,
        ),
        oid if oid == DES_EDE3_CBC => ContentCipher::TripleDesCbc(
            Some(parameters).filter(|iv| iv.is(OCTET_STRING) && !iv.constructed).ok_or_else(malformed)?.content,
        ),
        oid if oid == AES128_GCM || oid == AES192_GCM || oid == AES256_GCM => {
            // GCMParameters: the nonce and the tag length (12 by default).
            let members = parameters.children().filter(|_| parameters.is(SEQUENCE)).ok_or_else(malformed)?;
            let nonce =
                members.first().filter(|nonce| nonce.is(OCTET_STRING) && !nonce.constructed).ok_or_else(malformed)?;
            ContentCipher::AesGcm(nonce.content)
        }
        // RC2, single DES, ChaCha20, Camellia: not read.
        _ => return Err(malformed()),
    };
    if !encrypted.is_context(0) {
        return Err(malformed());
    }
    let content = encrypted.octets().ok_or_else(malformed)?;
    let authentication = if authenticated {
        // AuthAttributes [1], optional, then the tag.
        let attributes = fields.next_if(|field| field.is_context(1));
        let tag = fields.next().filter(|tag| tag.is(OCTET_STRING) && !tag.constructed).ok_or_else(malformed)?;
        let covered = match attributes {
            None => Vec::new(),
            // What the tag covers is the attributes as a SET written the
            // DER way (RFC 5083, section 2.2); one written with an open
            // length would have to be re-encoded first, which no sender
            // needs.
            Some(attributes) if attributes.definite => {
                let mut covered = attributes.raw.to_vec();
                covered[0] = 0x31;
                covered
            }
            Some(_) => return Err(malformed()),
        };
        Some((tag.content.to_vec(), covered))
    } else {
        None
    };
    Ok(Enveloped { recipients, cipher, content, authentication })
}

/// An integer's bytes without the zero bytes in front.
fn trimmed(integer: &[u8]) -> &[u8] {
    let zeros = integer.iter().take_while(|&&byte| byte == 0).count();
    &integer[zeros.min(integer.len().saturating_sub(1))..]
}

/// Whether a recipient entry is for a certificate.
///
/// Inputs: how the entry names its certificate, and the certificate.
/// Returns true when issuer and serial number match, or the key
/// identifier matches the certificate's.
fn names(id: &RecipientId<'_>, certificate: &Certificate) -> bool {
    let tbs = certificate.tbs_certificate();
    match id {
        RecipientId::IssuerAndSerial(issuer, serial) => {
            tbs.issuer().to_der().is_ok_and(|ours| ours == *issuer)
                && trimmed(tbs.serial_number().as_bytes()) == trimmed(serial)
        }
        RecipientId::KeyIdentifier(identifier) => tbs.extensions().is_some_and(|extensions| {
            extensions.iter().filter(|extension| extension.extn_id.to_string() == SUBJECT_KEY_IDENTIFIER).any(
                |extension| {
                    ber::read(extension.extn_value.as_bytes())
                        .is_some_and(|(value, _)| value.is(OCTET_STRING) && value.content == *identifier)
                },
            )
        }),
    }
}

/// Decrypt content with its message key.
///
/// Inputs: the parts of the message and the key. Returns the content, or
/// `None` when the key has the wrong length for the cipher, the padding
/// is wrong, or (AES-GCM) the authentication tag does not fit.
fn decrypt_content(message: &Enveloped<'_>, key: &[u8]) -> Option<Vec<u8>> {
    match (&message.cipher, &message.authentication) {
        (ContentCipher::AesCbc(iv), None) => match key.len() {
            16 => cbc::Decryptor::<aes::Aes128>::new_from_slices(key, iv)
                .ok()?
                .decrypt_padded_vec::<Pkcs7>(&message.content)
                .ok(),
            24 => cbc::Decryptor::<aes::Aes192>::new_from_slices(key, iv)
                .ok()?
                .decrypt_padded_vec::<Pkcs7>(&message.content)
                .ok(),
            32 => cbc::Decryptor::<aes::Aes256>::new_from_slices(key, iv)
                .ok()?
                .decrypt_padded_vec::<Pkcs7>(&message.content)
                .ok(),
            // Not an AES key length.
            _ => None,
        },
        (ContentCipher::TripleDesCbc(iv), None) => cbc::Decryptor::<des::TdesEde3>::new_from_slices(key, iv)
            .ok()?
            .decrypt_padded_vec::<Pkcs7>(&message.content)
            .ok(),
        (ContentCipher::AesGcm(nonce), Some((tag, covered))) => {
            if nonce.len() != 12 || tag.len() != 16 {
                // Other nonce and tag lengths are allowed and unused.
                return None;
            }
            let sealed = [message.content.as_slice(), tag.as_slice()].concat();
            let payload = Payload { msg: &sealed, aad: covered };
            let nonce = &Nonce::<U12>::try_from(*nonce).ok()?;
            match key.len() {
                16 => Aes128Gcm::new_from_slice(key).ok()?.decrypt(nonce, payload).ok(),
                24 => AesGcm::<aes::Aes192, U12>::new_from_slice(key).ok()?.decrypt(nonce, payload).ok(),
                32 => Aes256Gcm::new_from_slice(key).ok()?.decrypt(nonce, payload).ok(),
                // Not an AES key length.
                _ => None,
            }
        }
        // A cipher that authenticates in plain enveloped data, or one that
        // does not in authenticated data: not a combination that exists.
        (ContentCipher::AesGcm(_), None)
        | (ContentCipher::AesCbc(_), Some(_))
        | (ContentCipher::TripleDesCbc(_), Some(_)) => None,
    }
}

/// Whether a CMS object is encrypted data, judged by its first bytes.
///
/// Input: the object. Returns true for enveloped and authenticated
/// enveloped data that can be taken apart.
pub fn is_smime_encrypted(cms: &[u8]) -> bool {
    cms.len() <= MAX_CMS_BYTES && enveloped(cms).is_ok()
}

/// Open an encrypted S/MIME body.
///
/// Inputs: the CMS object (the decoded body of an `application/pkcs7-mime`
/// part) and the user's identities. The first identity that a recipient
/// entry names is asked to unwrap the message key. Returns the content
/// and the certificate that opened it, or why not (see
/// [`SmimeDecryption`]).
pub fn decrypt_smime(cms: &[u8], identities: &[&dyn SmimeIdentity]) -> SmimeDecryption {
    if cms.len() > MAX_CMS_BYTES {
        return SmimeDecryption::Damaged;
    }
    let message = match enveloped(cms) {
        Ok(message) => message,
        Err(Unreadable::NotEncrypted) => return SmimeDecryption::NotEncrypted,
        Err(Unreadable::Malformed) => return SmimeDecryption::Damaged,
    };
    let mut addressed = false;
    for identity in identities {
        let Ok(certificate) = Certificate::from_der(identity.certificate()) else { continue };
        for recipient in message.recipients.iter().filter(|recipient| names(&recipient.id, &certificate)) {
            let Some(wrap) = recipient.wrap else { continue };
            addressed = true;
            let Some(key) = identity.unwrap_key(wrap, recipient.wrapped) else { continue };
            if let Some(content) = decrypt_content(&message, &key) {
                return SmimeDecryption::Opened(SmimeOpened {
                    content,
                    certificate: identity.certificate().to_vec(),
                    authenticated: message.authentication.is_some(),
                });
            }
        }
    }
    if addressed {
        SmimeDecryption::Damaged
    } else {
        SmimeDecryption::NoKey
    }
}
