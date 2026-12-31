//! Reading what a certificate says about itself: who issued it, how long
//! it is valid, which mail addresses it names and whether it may sign
//! mail.

use x509_cert::der::asn1::BitString;
use x509_cert::der::oid::ObjectIdentifier;
use x509_cert::der::Decode;
use x509_cert::ext::pkix::name::GeneralName;
use x509_cert::ext::pkix::SubjectAltName;
use x509_cert::Certificate;

/// The organisation attribute of a name.
const ORGANIZATION: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.4.10");
/// The common name attribute of a name.
const COMMON_NAME: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.4.3");
/// The mail address attribute old certificates put in their subject.
const EMAIL_ADDRESS: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.2.840.113549.1.9.1");
/// The subject alternative name extension.
/// `id-on-SmtpUTF8Mailbox` (RFC 8398 §3): an `otherName` that holds a
/// mail address whose local part is not ASCII.
const SMTP_UTF8_MAILBOX: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.3.6.1.5.5.7.8.9");
const SUBJECT_ALT_NAME: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.17");
/// The key usage extension.
const KEY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.15");
/// The extended key usage extension.
const EXTENDED_KEY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.37");
/// The extended key usage that allows everything.
const ANY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.37.0");
/// The extended key usage for protecting mail.
const EMAIL_PROTECTION: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.3.6.1.5.5.7.3.4");

// Key usages, as bits of the first byte of the extension's bit string. DER
// numbers the bits of a bit string from the top.
/// The key usage of a key that signs.
const DIGITAL_SIGNATURE: u8 = 0b1000_0000;
/// The key usage `nonRepudiation`, also called `contentCommitment`.
const NON_REPUDIATION: u8 = 0b0100_0000;
/// The key usage of an RSA key that message keys are encrypted with.
pub(crate) const KEY_ENCIPHERMENT: u8 = 0b0010_0000;
/// The key usage of an elliptic curve key that keys are agreed on with.
pub(crate) const KEY_AGREEMENT: u8 = 0b0000_1000;

/// What a certificate says about itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CertificateInfo {
    /// The mail addresses it names, lower-cased; may be empty.
    pub emails: Vec<String>,
    /// Who issued it: the issuer's organisation, or failing that its
    /// common name; empty when it has neither.
    pub issuer: String,
    /// The start of its validity, as Unix seconds.
    pub not_before: i64,
    /// The end of its validity, as Unix seconds.
    pub not_after: i64,
    /// Whether its extensions let it sign mail (see
    /// `allows_signing_mail`): the rule a signature on incoming mail is
    /// judged by, so a certificate chosen for signing by it is one a
    /// reader accepts.
    pub signs_mail: bool,
}

impl CertificateInfo {
    /// Whether the certificate can sign mail at a moment.
    ///
    /// Input: the moment, Unix seconds. Returns true when the moment is
    /// inside its validity (the start included, the end not) and its
    /// extensions let it sign mail.
    pub fn can_sign_mail_at(&self, now: i64) -> bool {
        self.signs_mail && self.not_before <= now && now < self.not_after
    }
}

/// Read a certificate.
///
/// Input: the certificate, DER. Returns what it says about itself, or
/// `None` when the bytes are not a certificate.
pub fn certificate_info(der: &[u8]) -> Option<CertificateInfo> {
    let certificate = Certificate::from_der(der).ok()?;
    let tbs = certificate.tbs_certificate();
    let emails = named_addresses(&certificate).emails;
    Some(CertificateInfo {
        emails,
        issuer: issuer_name(&certificate),
        not_before: tbs.validity().not_before.to_unix_duration().as_secs() as i64,
        not_after: tbs.validity().not_after.to_unix_duration().as_secs() as i64,
        signs_mail: allows_signing_mail(&certificate),
    })
}

/// The mail addresses a certificate names, and whether that is all of
/// them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct NamedAddresses {
    /// The addresses that could be read, each in the form mailboxes are
    /// compared by ([`rimu_model::mailbox_key`]), without repeats:
    /// the `rfc822Name` and `SmtpUTF8Mailbox` (RFC 8398, for an address
    /// with a non-ASCII local part) entries of its subject alternative
    /// names, then the `emailAddress` attributes of its subject.
    pub(crate) emails: Vec<String>,
    /// Whether every place an address can stand in was decoded. False
    /// when a subject alternative name extension, an `SmtpUTF8Mailbox`
    /// in it or an `emailAddress` attribute is there and could not be
    /// read: the certificate may
    /// name addresses that are not in `emails`.
    pub(crate) all_read: bool,
}

/// Read the mail addresses a certificate names.
///
/// Input: the certificate. A place that cannot be decoded is passed over
/// and remembered, so a caller that must know the certificate names
/// nobody (or nobody else) can tell "none" from "could not tell".
/// Returns the addresses that were read and whether that is all of them.
pub(crate) fn named_addresses(certificate: &Certificate) -> NamedAddresses {
    let tbs = certificate.tbs_certificate();
    let mut emails: Vec<String> = Vec::new();
    let mut all_read = true;
    // In the form mailboxes are compared by: a local part outside ASCII
    // is kept as the certificate has it.
    let mut add = |email: &str| {
        let email = rimu_model::mailbox_key(email);
        if !email.is_empty() && !emails.contains(&email) {
            emails.push(email);
        }
    };
    for extension in tbs.extensions().into_iter().flatten().filter(|extension| extension.extn_id == SUBJECT_ALT_NAME) {
        match SubjectAltName::from_der(extension.extn_value.as_bytes()) {
            Ok(names) => {
                for name in names.0 {
                    match name {
                        GeneralName::Rfc822Name(email) => add(email.as_str()),
                        // RFC 8398 §3: an address with a non-ASCII local
                        // part stands here, as a UTF-8 string.
                        GeneralName::OtherName(other) if other.type_id == SMTP_UTF8_MAILBOX => {
                            match other.value.decode_as::<x509_cert::der::asn1::Utf8StringRef<'_>>() {
                                Ok(email) => add(email.as_str()),
                                Err(_) => all_read = false,
                            }
                        }
                        // Other names are not mail addresses.
                        GeneralName::OtherName(_)
                        | GeneralName::DnsName(_)
                        | GeneralName::DirectoryName(_)
                        | GeneralName::EdiPartyName(_)
                        | GeneralName::UniformResourceIdentifier(_)
                        | GeneralName::IpAddress(_)
                        | GeneralName::RegisteredId(_) => {}
                    }
                }
            }
            Err(_) => all_read = false,
        }
    }
    for attribute in tbs.subject().iter_rdn().flat_map(|rdn| rdn.iter()).filter(|a| a.oid == EMAIL_ADDRESS) {
        match attribute.value.decode_as::<x509_cert::der::asn1::Ia5StringRef<'_>>() {
            Ok(email) => add(email.as_str()),
            Err(_) => all_read = false,
        }
    }
    NamedAddresses { emails, all_read }
}

/// Whether a certificate may be used to sign mail, by Rimu's own reading
/// of it. For incoming mail the Mac's policy is asked too; this check
/// does not depend on what a system update makes of that policy, and it
/// is the one a certificate for signing outgoing mail is chosen by.
///
/// Input: the certificate. Two extensions can limit it: extended key
/// usage must allow mail ([`allows_mail`]; a web server's certificate does
/// not), and key usage must allow `digitalSignature` or `nonRepudiation`
/// (RFC 8550, section 4.4.2), so a certificate made only for encrypting to
/// its holder signs nothing. Returns false too when an extension that is
/// present cannot be read.
pub(crate) fn allows_signing_mail(certificate: &Certificate) -> bool {
    allows_mail(certificate) && allows_key_use(certificate, DIGITAL_SIGNATURE | NON_REPUDIATION)
}

/// Whether a certificate's extended key usage lets it be used for mail.
///
/// Input: the certificate. Returns true when it has no such extension,
/// which means no limit, or the extension lists mail protection or "any";
/// false otherwise and when the extension cannot be read.
pub(crate) fn allows_mail(certificate: &Certificate) -> bool {
    extension(certificate, EXTENDED_KEY_USAGE).is_none_or(|extension| {
        Vec::<ObjectIdentifier>::from_der(extension.extn_value.as_bytes())
            .is_ok_and(|usages| usages.iter().any(|usage| *usage == EMAIL_PROTECTION || *usage == ANY_USAGE))
    })
}

/// Whether a certificate's key usage lets its key do something.
///
/// Inputs: the certificate and the key usages that would do, as bits of the
/// extension's first byte ([`KEY_ENCIPHERMENT`] and the others). Returns
/// true when it has no such extension, which means no limit, or the
/// extension has one of the bits; false otherwise and when the extension
/// cannot be read.
pub(crate) fn allows_key_use(certificate: &Certificate, usages: u8) -> bool {
    extension(certificate, KEY_USAGE).is_none_or(|extension| {
        BitString::from_der(extension.extn_value.as_bytes())
            .is_ok_and(|bits| bits.raw_bytes().first().is_some_and(|first| first & usages != 0))
    })
}

/// Whether a certificate has a Key Usage extension.
///
/// Input: the certificate. Returns true when it does, readable or not.
#[cfg(target_os = "macos")]
pub(crate) fn has_key_usage(certificate: &Certificate) -> bool {
    extension(certificate, KEY_USAGE).is_some()
}

/// One extension of a certificate.
///
/// Inputs: the certificate and the extension's identifier. Returns the
/// extension, or `None` when the certificate does not have it.
fn extension(certificate: &Certificate, id: ObjectIdentifier) -> Option<&x509_cert::ext::Extension> {
    certificate.tbs_certificate().extensions()?.iter().find(|extension| extension.extn_id == id)
}

/// Who issued a certificate, in a word or two.
///
/// Input: the certificate. Returns the organisation in its issuer
/// name, or failing that the common name, or an empty string.
pub(crate) fn issuer_name(certificate: &Certificate) -> String {
    let attribute = |wanted: ObjectIdentifier| {
        certificate.tbs_certificate().issuer().iter_rdn().flat_map(|rdn| rdn.iter()).find_map(|attribute| {
            if attribute.oid != wanted {
                return None;
            }
            let value = &attribute.value;
            let text = value
                .decode_as::<x509_cert::der::asn1::Utf8StringRef<'_>>()
                .map(|s| s.as_str().to_string())
                .or_else(|_| {
                    value.decode_as::<x509_cert::der::asn1::PrintableStringRef<'_>>().map(|s| s.as_str().to_string())
                })
                .or_else(|_| {
                    value.decode_as::<x509_cert::der::asn1::Ia5StringRef<'_>>().map(|s| s.as_str().to_string())
                })
                .or_else(|_| {
                    value.decode_as::<x509_cert::der::asn1::TeletexStringRef<'_>>().map(|s| s.as_str().to_string())
                })
                .ok()?;
            let text = text.trim().to_string();
            (!text.is_empty()).then_some(text)
        })
    };
    attribute(ORGANIZATION).or_else(|| attribute(COMMON_NAME)).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_addresses_issuer_and_end_of_a_certificate() {
        let info = certificate_info(include_bytes!("../tests/fixtures/smime-reader.der")).unwrap();
        assert_eq!(info.emails, ["reader@rimu.example".to_string()]);
        assert_eq!(info.issuer, "Petrova Studio CA");
        assert!(info.not_after > 1_798_761_600, "valid past 2027");
        assert_eq!(certificate_info(b"not a certificate"), None);
    }

    /// An address with a non-ASCII local part stands in an
    /// `SmtpUTF8Mailbox` other name (RFC 8398), not in an `rfc822Name`.
    #[test]
    fn reads_an_internationalized_address() {
        let der = include_bytes!("../tests/fixtures/smime-signer-utf8.der");
        let info = certificate_info(der).unwrap();
        assert_eq!(info.emails, ["rémi@rimu.example".to_string()]);
        assert!(info.signs_mail);
        let named = named_addresses(&Certificate::from_der(der).unwrap());
        assert!(named.all_read);

        // The same name with a value that is not a UTF-8 string: the
        // certificate is not known to name nobody.
        let mut damaged = der.to_vec();
        let oid = [0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x08, 0x09];
        let at = damaged.windows(oid.len()).position(|window| window == oid).expect("the other name") + oid.len();
        // After the OID: the [0] wrapper, its length, then the string's tag.
        assert_eq!((damaged[at], damaged[at + 2]), (0xa0, 0x0c), "a UTF8String in [0]");
        damaged[at + 2] = 0x04;
        let named = named_addresses(&Certificate::from_der(&damaged).unwrap());
        assert!(named.emails.is_empty() && !named.all_read);

        // The controls: an ordinary address, and a certificate with none.
        let ordinary =
            named_addresses(&Certificate::from_der(include_bytes!("../tests/fixtures/smime-signer-ok.der")).unwrap());
        assert_eq!((ordinary.emails, ordinary.all_read), (vec!["signer@rimu.example".to_string()], true));
        let none = named_addresses(&Certificate::from_der(include_bytes!("../tests/fixtures/smime-ca.der")).unwrap());
        assert!(none.emails.is_empty() && none.all_read);
    }

    /// 15 December 2026, inside the validity of the "ok" certificate.
    const NOW: i64 = 1_797_000_000;

    #[test]
    fn only_a_certificate_valid_now_and_made_for_signing_mail_can_sign() {
        let read = |der: &[u8]| certificate_info(der).unwrap();
        let ok = read(include_bytes!("../tests/fixtures/smime-signer-ok.der"));
        assert_eq!(ok.emails, ["signer@rimu.example".to_string()]);
        assert!(ok.signs_mail && ok.can_sign_mail_at(NOW));
        // The bounds: the first second counts, the last does not.
        assert!(ok.can_sign_mail_at(ok.not_before) && !ok.can_sign_mail_at(ok.not_before - 1));
        assert!(ok.can_sign_mail_at(ok.not_after - 1) && !ok.can_sign_mail_at(ok.not_after));

        let future = read(include_bytes!("../tests/fixtures/smime-signer-future.der"));
        assert!(future.signs_mail && !future.can_sign_mail_at(NOW), "not valid yet");
        let expired = read(include_bytes!("../tests/fixtures/smime-signer-expired.der"));
        assert!(expired.signs_mail && !expired.can_sign_mail_at(NOW), "no longer valid");
        let encrypts = read(include_bytes!("../tests/fixtures/smime-signer-encrypt-only.der"));
        assert!(!encrypts.signs_mail && !encrypts.can_sign_mail_at(NOW), "key usage keyEncipherment only");
        let web = read(include_bytes!("../tests/fixtures/smime-signer-web.der"));
        assert!(!web.signs_mail && !web.can_sign_mail_at(NOW), "extended key usage serverAuth only");
        // A certificate without either extension is not limited.
        assert!(read(include_bytes!("../tests/fixtures/smime-reader.der")).signs_mail);
    }
}
