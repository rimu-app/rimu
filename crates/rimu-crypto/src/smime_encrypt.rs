//! Encrypting outgoing mail with S/MIME (CMS enveloped data, RFC 5652 and
//! RFC 8551).
//!
//! The content is encrypted with AES-256 in CBC mode under a key made for
//! this one message, and that key is wrapped once per certificate. The
//! format is the one every mail program reads. CBC has no integrity check
//! of its own; what shows a change is the signature the caller has put
//! inside.
//!
//! For an RSA certificate the message key is encrypted with PKCS #1 version
//! 1.5 padding, not OAEP, which not every program can open. For an elliptic
//! curve certificate (P-256, P-384) a wrapping key is agreed on between the
//! certificate's key and one made for this message and recipient, and the
//! message key is wrapped with it (RFC 5753: ephemeral-static ECDH, AES-256
//! key wrap). Rimu writes such an entry and cannot open one yet (see
//! [`crate::KeyWrap`]).

use aes::cipher::block_padding::Pkcs7;
use aes::cipher::{BlockModeEncrypt, KeyInit, KeyIvInit};
use aes_kw::KwAes256;
use p256::elliptic_curve::ecdh::{EphemeralSecret, SharedSecret};
use p256::elliptic_curve::sec1::{FromSec1Point, ModulusSize, ToSec1Point};
use p256::elliptic_curve::{AffinePoint, CurveArithmetic, FieldBytesSize, Generate, PublicKey};
use rand::Rng;
use sha2::{Digest, Sha256, Sha384};
use x509_cert::der::Decode;
use x509_cert::Certificate;
use zeroize::{Zeroize, Zeroizing};

use crate::ber::{self, INTEGER, SEQUENCE, SET};
use crate::der_writer::{context, context_octets, element, identifier, octets, sequence, CONSTRUCTED};
use crate::smime_decrypt::{AES256_CBC, ENVELOPED_DATA, RSA_PKCS1};
use crate::smime_recipient::{encryption_key, RecipientKey, SmimeUnusable};

/// `id-data`, 1.2.840.113549.1.7.1: what is inside is plain bytes, for mail
/// a MIME entity.
const DATA: &[u8] = &[0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01];
/// `id-ecPublicKey`, 1.2.840.10045.2.1.
const EC_PUBLIC_KEY: &[u8] = &[0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01];
/// `dhSinglePass-stdDH-sha256kdf-scheme`, 1.3.132.1.11.1.
const ECDH_SHA256: &[u8] = &[0x2B, 0x81, 0x04, 0x01, 0x0B, 0x01];
/// `dhSinglePass-stdDH-sha384kdf-scheme`, 1.3.132.1.11.2.
const ECDH_SHA384: &[u8] = &[0x2B, 0x81, 0x04, 0x01, 0x0B, 0x02];
/// `id-aes256-wrap`, 2.16.840.1.101.3.4.1.45.
const AES256_WRAP: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2D];

/// The tag of a bit string.
const BIT_STRING: u8 = 3;
/// The element NULL.
const NULL: &[u8] = &[0x05, 0x00];

/// The length of an AES-256 key, in bytes.
const KEY_BYTES: usize = 32;
/// The length of an AES block and so of the initialization vector.
const BLOCK_BYTES: usize = 16;
/// How much longer a key is once it is wrapped with AES.
const WRAP_BYTES: usize = 8;

/// Why a message could not be encrypted with S/MIME.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SmimeEncryptError {
    /// Mail cannot be encrypted to one of the certificates.
    CertificateNotUsable {
        /// Its place in the list that was passed, counted from 0.
        index: usize,
        /// Why not. Dates and trust are not looked at here, so it is
        /// never one of the reasons that come from them.
        reason: SmimeUnusable,
    },
    /// The list of certificates is empty.
    NoCertificates,
}

/// Encrypt content to certificates.
///
/// Inputs: the content (a MIME entity with its own header, every line
/// ending in CRLF, already signed if it is to be signed) and the
/// certificates, DER, which must include the sender's own if the sender is
/// to read the message later. A certificate that is in the list twice gets
/// one entry. Each must allow encrypting mail and have a key of a supported
/// kind; whether it is in date and trusted is not looked at here and is the
/// caller's to ask first ([`crate::check_smime_recipient`]). Every
/// recipient can see the issuer and serial number of all the certificates.
/// Returns the CMS object, DER: the body of an `application/pkcs7-mime;
/// smime-type=enveloped-data` part before base64. On an error nothing is
/// handed out: a message is never encrypted to some of the certificates
/// only.
pub fn encrypt_smime(content: &[u8], certificates: &[Vec<u8>]) -> Result<Vec<u8>, SmimeEncryptError> {
    if certificates.is_empty() {
        return Err(SmimeEncryptError::NoCertificates);
    }
    let mut rng = rand::rng();
    let mut key = Zeroizing::new([0u8; KEY_BYTES]);
    rng.fill_bytes(&mut key[..]);
    let mut entries = Vec::with_capacity(certificates.len());
    let mut agreed = false;
    for (index, der) in certificates.iter().enumerate() {
        if certificates[..index].contains(der) {
            continue;
        }
        let entry = Recipient::read(der)
            .and_then(|recipient| {
                agreed |= recipient.is_agreed();
                recipient.entry(&key)
            })
            .map_err(|reason| SmimeEncryptError::CertificateNotUsable { index, reason })?;
        entries.push(entry);
    }
    // DER writes the members of a set in the order of their bytes.
    entries.sort();
    let entries: Vec<&[u8]> = entries.iter().map(Vec::as_slice).collect();

    let mut iv = [0u8; BLOCK_BYTES];
    rng.fill_bytes(&mut iv);
    let encrypted =
        cbc::Encryptor::<aes::Aes256>::new((&*key).into(), (&iv).into()).encrypt_padded_vec::<Pkcs7>(content);
    let encrypted_content = sequence(&[
        &identifier(DATA),
        &sequence(&[&identifier(AES256_CBC), &octets(&iv)]),
        &context_octets(0, &encrypted),
    ]);
    // RFC 5652, section 6.1: version 0 when every entry is of version 0,
    // which those for RSA keys are, and 2 otherwise.
    let version = integer(if agreed { 2 } else { 0 });
    let enveloped = sequence(&[&version, &element(SET | CONSTRUCTED, &entries), &encrypted_content]);
    Ok(sequence(&[&identifier(ENVELOPED_DATA), &context(0, &[&enveloped])]))
}

/// Write a small integer.
///
/// Input: the value, 0 to 127. Returns the element.
fn integer(value: u8) -> Vec<u8> {
    element(INTEGER, &[&[value]])
}

/// A certificate the message key is wrapped for.
struct Recipient {
    /// The certificate's issuer and serial number, as a CMS object names it
    /// (`IssuerAndSerialNumber`).
    id: Vec<u8>,
    /// The certificate's key.
    key: RecipientKey,
}

impl Recipient {
    /// Read a certificate mail is to be encrypted to.
    ///
    /// Input: the certificate, DER. Returns what is needed of it, or why
    /// mail cannot be encrypted to it, its dates and issuer aside.
    fn read(der: &[u8]) -> Result<Self, SmimeUnusable> {
        let certificate = Certificate::from_der(der).map_err(|_| SmimeUnusable::NotACertificate)?;
        let id = issuer_and_serial(der).ok_or(SmimeUnusable::NotACertificate)?;
        Ok(Self { id, key: encryption_key(&certificate)? })
    }

    /// Whether the entry for this certificate is one for key agreement,
    /// which a CMS object has to announce with a higher version.
    fn is_agreed(&self) -> bool {
        match self.key {
            RecipientKey::Rsa(_) => false,
            RecipientKey::P256(_) | RecipientKey::P384(_) => true,
        }
    }

    /// Wrap the message key for this certificate.
    ///
    /// Input: the message key. Returns the entry for the message's list of
    /// recipients (`RecipientInfo`), or [`SmimeUnusable::UnsupportedKey`]
    /// when the certificate's key does not take it.
    fn entry(&self, message_key: &[u8; KEY_BYTES]) -> Result<Vec<u8>, SmimeUnusable> {
        let entry = match &self.key {
            RecipientKey::Rsa(key) => {
                key.encrypt(&mut rand::rng(), rsa::Pkcs1v15Encrypt, message_key).ok().map(|wrapped| {
                    let algorithm = sequence(&[&identifier(RSA_PKCS1), NULL]);
                    sequence(&[&integer(0), &self.id, &algorithm, &octets(&wrapped)])
                })
            }
            RecipientKey::P256(key) => agreed_entry::<_, Sha256>(&self.id, key, ECDH_SHA256, message_key),
            RecipientKey::P384(key) => agreed_entry::<_, Sha384>(&self.id, key, ECDH_SHA384, message_key),
        };
        entry.ok_or(SmimeUnusable::UnsupportedKey)
    }
}

/// How a CMS object names a certificate.
///
/// Input: the certificate, DER. Returns an `IssuerAndSerialNumber` whose two
/// members are the certificate's own bytes, not a new encoding of what they
/// say: other programs compare them byte for byte. `None` when the bytes do
/// not have the shape of a certificate.
fn issuer_and_serial(der: &[u8]) -> Option<Vec<u8>> {
    let (certificate, _) = ber::read(der)?;
    let body = certificate.children()?.into_iter().next()?;
    // An optional version under [0], the serial number, the signature
    // algorithm, the issuer.
    let mut fields = body.children()?.into_iter().skip_while(|field| field.is_context(0));
    let serial = fields.next().filter(|serial| serial.is(INTEGER))?;
    let issuer = fields.nth(1).filter(|issuer| issuer.is(SEQUENCE))?;
    Some(sequence(&[issuer.raw, serial.raw]))
}

/// Wrap the message key for an elliptic curve key.
///
/// Inputs: how the certificate is named, its key, the identifier of the
/// agreement scheme, whose hash is `D`, and the message key. A key pair is
/// made for this entry alone and its secret half is wiped afterwards.
/// Returns the entry (`KeyAgreeRecipientInfo` under its tag), or `None` when
/// the key cannot be wrapped.
fn agreed_entry<C, D>(id: &[u8], theirs: &PublicKey<C>, scheme: &[u8], message_key: &[u8]) -> Option<Vec<u8>>
where
    C: CurveArithmetic,
    D: Digest,
    AffinePoint<C>: FromSec1Point<C> + ToSec1Point<C>,
    FieldBytesSize<C>: ModulusSize,
{
    let ours = EphemeralSecret::<C>::generate_from_rng(&mut rand::rng());
    let shared: SharedSecret<C> = ours.diffie_hellman(theirs);
    let wrapping_key = wrapping_key::<D>(shared.raw_secret_bytes());
    let mut buffer = [0u8; KEY_BYTES + WRAP_BYTES];
    let wrapped = KwAes256::new((&*wrapping_key).into()).wrap_key(message_key, &mut buffer).ok()?;

    // The point in full, after the count of unused bits of a bit string.
    let point = ours.public_key().to_sec1_point(false);
    // OriginatorPublicKey under [1] in the place of its own tag. The curve
    // is the certificate's, so the algorithm carries no parameters.
    let originator =
        context(1, &[&sequence(&[&identifier(EC_PUBLIC_KEY)]), &element(BIT_STRING, &[&[0], point.as_bytes()])]);
    Some(context(
        1,
        &[
            &integer(3),
            &context(0, &[&originator]),
            &sequence(&[&identifier(scheme), &wrap_algorithm()]),
            &sequence(&[&sequence(&[id, &octets(wrapped)])]),
        ],
    ))
}

/// The algorithm a message key is wrapped with after a key agreement:
/// AES-256 key wrap, which has no parameters.
fn wrap_algorithm() -> Vec<u8> {
    sequence(&[&identifier(AES256_WRAP)])
}

/// Turn an agreed secret into the key that wraps the message key.
///
/// Input: the shared secret. The key is the start of one round of the key
/// derivation of ANSI X9.63 with the hash `D` (at least 32 bytes long),
/// over the secret, the counter 1 and what the key is for
/// (`ECC-CMS-SharedInfo`, RFC 5753 section 7.2). Returns it.
fn wrapping_key<D: Digest>(shared: &[u8]) -> Zeroizing<[u8; KEY_BYTES]> {
    let key_bits = (KEY_BYTES as u32 * 8).to_be_bytes();
    let purpose = sequence(&[&wrap_algorithm(), &context(2, &[&octets(&key_bits)])]);
    let mut digest = D::new();
    digest.update(shared);
    digest.update(1u32.to_be_bytes());
    digest.update(&purpose);
    let mut derived = digest.finalize();
    let mut key = Zeroizing::new([0u8; KEY_BYTES]);
    key.copy_from_slice(&derived[..KEY_BYTES]);
    derived.as_mut_slice().zeroize();
    key
}

#[cfg(test)]
mod tests {
    use p256::pkcs8::DecodePrivateKey;

    use super::*;
    use crate::ber::{Element, OCTET_STRING};

    const RSA: &[u8] = include_bytes!("../tests/fixtures/smime-recipient-rsa.der");
    const P256: &[u8] = include_bytes!("../tests/fixtures/smime-recipient-p256.der");
    const P256_KEY: &[u8] = include_bytes!("../tests/fixtures/smime-recipient-p256.key.der");
    const P384: &[u8] = include_bytes!("../tests/fixtures/smime-recipient-p384.der");
    const P384_KEY: &[u8] = include_bytes!("../tests/fixtures/smime-recipient-p384.key.der");

    /// The members of an element that is made of others.
    fn members<'a>(element: &Element<'a>) -> Vec<Element<'a>> {
        element.children().unwrap()
    }

    /// The parts of a message: its version, the recipient entries and the
    /// encrypted content's `EncryptedContentInfo`.
    fn parts(cms: &[u8]) -> (u8, Vec<Element<'_>>, Element<'_>) {
        let (info, rest) = ber::read(cms).unwrap();
        assert!(rest.is_empty());
        let enveloped = members(&members(&info)[1])[0];
        let [version, recipients, content] = members(&enveloped)[..] else { panic!("three members") };
        (version.content[0], members(&recipients), content)
    }

    /// Unwrap the message key of a key agreement entry the way its
    /// recipient does.
    ///
    /// Inputs: the entry, the recipient's private key, and the scheme's
    /// identifier with its hash `D`. Returns the message key.
    fn unwrap<C, D>(entry: &Element<'_>, ours: &p256::elliptic_curve::SecretKey<C>, scheme: &[u8]) -> Vec<u8>
    where
        C: CurveArithmetic,
        D: Digest,
        AffinePoint<C>: FromSec1Point<C> + ToSec1Point<C>,
        FieldBytesSize<C>: ModulusSize,
    {
        assert!(entry.is_context(1));
        let [version, originator, algorithm, keys] = members(entry)[..] else { panic!("four members") };
        assert_eq!(version.content, [3]);
        assert_eq!(members(&algorithm)[0].content, scheme);
        let point = members(&members(&originator)[0])[1].content;
        let theirs = PublicKey::<C>::from_sec1_bytes(&point[1..]).unwrap();
        let shared = p256::elliptic_curve::ecdh::diffie_hellman(ours.to_nonzero_scalar(), theirs.as_affine());
        let wrapped = members(&members(&keys)[0])[1];
        assert!(wrapped.is(OCTET_STRING));
        let mut key = [0u8; KEY_BYTES];
        KwAes256::new((&*wrapping_key::<D>(shared.raw_secret_bytes())).into())
            .unwrap_key(wrapped.content, &mut key)
            .unwrap();
        key.to_vec()
    }

    #[test]
    fn a_key_agreed_on_with_a_certificate_opens_with_its_private_key() {
        let message_key = [7u8; KEY_BYTES];
        let entry = Recipient::read(P256).unwrap().entry(&message_key).unwrap();
        let ours = p256::SecretKey::from_pkcs8_der(P256_KEY).unwrap();
        assert_eq!(unwrap::<_, Sha256>(&ber::read(&entry).unwrap().0, &ours, ECDH_SHA256), message_key);

        let entry = Recipient::read(P384).unwrap().entry(&message_key).unwrap();
        let ours = p384::SecretKey::from_pkcs8_der(P384_KEY).unwrap();
        assert_eq!(unwrap::<_, Sha384>(&ber::read(&entry).unwrap().0, &ours, ECDH_SHA384), message_key);
    }

    #[test]
    fn the_message_says_what_it_is_and_names_certificates_by_their_own_bytes() {
        let cms = encrypt_smime(b"hello", &[RSA.to_vec()]).unwrap();
        let (version, recipients, content) = parts(&cms);
        assert_eq!((version, recipients.len()), (0, 1));
        let [entry_version, id, algorithm, _] = members(&recipients[0])[..] else { panic!("four members") };
        assert_eq!(entry_version.content, [0]);
        assert_eq!(members(&algorithm)[0].content, RSA_PKCS1);
        for part in members(&id) {
            assert!(RSA.windows(part.raw.len()).any(|window| window == part.raw), "as in the certificate");
        }
        let [kind, cipher, encrypted] = members(&content)[..] else { panic!("three members") };
        assert_eq!(kind.content, DATA);
        assert_eq!(members(&cipher)[0].content, AES256_CBC);
        assert_eq!(encrypted.content.len(), BLOCK_BYTES);

        let cms = encrypt_smime(b"hello", &[RSA.to_vec(), P256.to_vec(), P384.to_vec()]).unwrap();
        let (version, recipients, _) = parts(&cms);
        assert_eq!((version, recipients.len()), (2, 3));
        let entries: Vec<&[u8]> = recipients.iter().map(|recipient| recipient.raw).collect();
        assert!(entries.is_sorted(), "a set in DER");
    }
}
