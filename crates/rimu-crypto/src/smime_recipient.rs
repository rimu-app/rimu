//! Whether mail can be encrypted to an S/MIME certificate, and the key in
//! it that is used for that.

use rsa::pkcs1::DecodeRsaPublicKey;
use rsa::traits::PublicKeyParts;
use x509_cert::der::oid::ObjectIdentifier;
use x509_cert::der::Decode;
use x509_cert::Certificate;

use crate::certificate::{allows_key_use, allows_mail, KEY_AGREEMENT, KEY_ENCIPHERMENT};

/// `rsaEncryption`, the algorithm of an RSA key that may encrypt.
const RSA: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.2.840.113549.1.1.1");
/// `id-ecPublicKey`, the algorithm of an elliptic curve key.
const EC: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.2.840.10045.2.1");
/// The curve P-256.
const P256: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.2.840.10045.3.1.7");
/// The curve P-384.
const P384: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.3.132.0.34");

/// The shortest RSA key mail is encrypted to, in bits. Shorter keys are
/// within reach of being broken, and certificates have not been issued for
/// them for years.
const MIN_RSA_BITS: u32 = 2048;

/// Why mail cannot be encrypted to a certificate.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SmimeUnusable {
    /// The bytes are not a certificate.
    NotACertificate,
    /// Its validity has ended.
    Expired,
    /// Its validity has not begun.
    NotYetValid,
    /// It says it is for something else: its key usage does not include
    /// encrypting (`keyEncipherment` for an RSA key, `keyAgreement` for an
    /// elliptic curve key), or its extended key usage does not include
    /// mail.
    NotForEncrypting,
    /// Its key is of a kind mail is not encrypted to here: neither RSA with
    /// 2048 to 8192 bits nor on the curves P-256 and P-384.
    UnsupportedKey,
    /// This Mac does not trust it for mail: no chain leads to a trusted
    /// root, or the Mac's own rules refuse it.
    NotTrusted,
}

/// The public key of a certificate, of a kind mail is encrypted to.
pub(crate) enum RecipientKey {
    /// An RSA key: the message key is encrypted with it.
    Rsa(rsa::PublicKey),
    /// A key on P-256: a wrapping key is agreed on with it.
    P256(p256::PublicKey),
    /// A key on P-384, used the same way.
    P384(p384::PublicKey),
}

/// Read the public key of a certificate.
///
/// Input: the certificate. Returns the key, or `None` when it is of a kind
/// mail is not encrypted to (see [`SmimeUnusable::UnsupportedKey`]) or is
/// not well-formed, such as a point that is not on its curve.
fn public_key(certificate: &Certificate) -> Option<RecipientKey> {
    let info = certificate.tbs_certificate().subject_public_key_info();
    let bits = info.subject_public_key.as_bytes()?;
    if info.algorithm.oid == RSA {
        let key = rsa::PublicKey::from_pkcs1_der(bits).ok()?;
        return (key.n().bit_width() >= MIN_RSA_BITS).then_some(RecipientKey::Rsa(key));
    }
    if info.algorithm.oid != EC {
        return None;
    }
    let curve: ObjectIdentifier = info.algorithm.parameters.as_ref()?.decode_as().ok()?;
    if curve == P256 {
        p256::PublicKey::from_sec1_bytes(bits).ok().map(RecipientKey::P256)
    } else if curve == P384 {
        p384::PublicKey::from_sec1_bytes(bits).ok().map(RecipientKey::P384)
    } else {
        // Any other curve: the set of them is open.
        None
    }
}

/// The key mail to a certificate is encrypted with, judged by what the
/// certificate says of itself, its dates and issuer aside.
///
/// Input: the certificate. Returns the key, or
/// [`SmimeUnusable::NotForEncrypting`] or [`SmimeUnusable::UnsupportedKey`].
/// The certificate of a key of an unsupported kind is only called "not for
/// encrypting" when its key usage rules out both ways of encrypting.
pub(crate) fn encryption_key(certificate: &Certificate) -> Result<RecipientKey, SmimeUnusable> {
    let key = public_key(certificate);
    let key_use = match &key {
        Some(RecipientKey::Rsa(_)) => KEY_ENCIPHERMENT,
        Some(RecipientKey::P256(_) | RecipientKey::P384(_)) => KEY_AGREEMENT,
        None => KEY_ENCIPHERMENT | KEY_AGREEMENT,
    };
    if !allows_mail(certificate) || !allows_key_use(certificate, key_use) {
        return Err(SmimeUnusable::NotForEncrypting);
    }
    key.ok_or(SmimeUnusable::UnsupportedKey)
}

/// Whether Rimu can open mail that is encrypted to a certificate, given its
/// private key.
///
/// Input: the certificate, DER. Returns true for one with an RSA key, the
/// kind [`crate::decrypt_smime`] reads; false for any other key and for
/// bytes that are not a certificate.
pub fn opens_smime(certificate: &[u8]) -> bool {
    let parsed = Certificate::from_der(certificate).ok();
    match parsed.as_ref().and_then(public_key) {
        Some(RecipientKey::Rsa(_)) => true,
        Some(RecipientKey::P256(_) | RecipientKey::P384(_)) | None => false,
    }
}

/// Whether mail may be encrypted to a certificate at a time.
///
/// Inputs: the certificate, DER; other certificates that may stand between
/// it and its root, DER, such as the ones its holder's signed mail carried
/// (none of them is trusted for being passed here); certificates to trust
/// as roots besides the ones this Mac trusts (tests pass their own root;
/// the app passes none); and the time, Unix seconds. Returns `Ok` when the
/// time is inside the certificate's validity (the start included, the end
/// not), its key usage and extended key usage allow encrypting mail or are
/// absent, its key is of a supported kind, and the Mac trusts it for mail
/// at that time; otherwise the first of these that fails, in this order.
/// The Mac's rules for mail are stricter in one point: they refuse a
/// certificate whose extended key usage is "any" without naming mail, so
/// such a one is [`SmimeUnusable::NotTrusted`], as it is for signatures.
/// Whose certificate it is, is the caller's question: compare
/// [`crate::CertificateInfo::emails`] with the recipient's address. Nothing
/// is fetched from the network and revocation is not checked, as for
/// signatures ([`crate::verify_smime`]). On other systems nothing can be
/// said about trust, and that check is left out.
pub fn check_smime_recipient(
    certificate: &[u8],
    intermediates: &[Vec<u8>],
    extra_roots: &[Vec<u8>],
    now: i64,
) -> Result<(), SmimeUnusable> {
    let parsed = Certificate::from_der(certificate).map_err(|_| SmimeUnusable::NotACertificate)?;
    let validity = parsed.tbs_certificate().validity();
    if now >= validity.not_after.to_unix_duration().as_secs() as i64 {
        return Err(SmimeUnusable::Expired);
    }
    if now < validity.not_before.to_unix_duration().as_secs() as i64 {
        return Err(SmimeUnusable::NotYetValid);
    }
    let key = encryption_key(&parsed)?;
    if is_trusted(certificate, &parsed, &key, intermediates, extra_roots, now) {
        Ok(())
    } else {
        Err(SmimeUnusable::NotTrusted)
    }
}

/// Whether this Mac trusts a certificate for encrypting mail to it.
///
/// Inputs: the certificate as DER and parsed, its key, and the rest as for
/// [`check_smime_recipient`]. Returns true when it does.
#[cfg(target_os = "macos")]
fn is_trusted(
    der: &[u8],
    certificate: &Certificate,
    key: &RecipientKey,
    intermediates: &[Vec<u8>],
    extra_roots: &[Vec<u8>],
    now: i64,
) -> bool {
    use crate::smime_trust::{trusts_certificate, MailUse};
    let mail_use = match key {
        RecipientKey::Rsa(_) => MailUse::KeyEncipherment,
        RecipientKey::P256(_) | RecipientKey::P384(_) => MailUse::KeyAgreement,
    };
    let has_key_usage = crate::certificate::has_key_usage(certificate);
    trusts_certificate(der, intermediates, extra_roots, mail_use, has_key_usage, now)
}

/// Whether the system trusts a certificate for encrypting mail to it.
///
/// Inputs: as on the Mac. Returns true: this system has no S/MIME backend
/// to ask yet.
#[cfg(not(target_os = "macos"))]
fn is_trusted(
    _der: &[u8],
    _certificate: &Certificate,
    _key: &RecipientKey,
    _intermediates: &[Vec<u8>],
    _extra_roots: &[Vec<u8>],
    _now: i64,
) -> bool {
    true
}
