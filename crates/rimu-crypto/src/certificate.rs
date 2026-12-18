//! Reading what a certificate says about itself: who issued it, how long
//! it is valid and which mail addresses it names.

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
const SUBJECT_ALT_NAME: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.17");

/// What a certificate says about itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CertificateInfo {
    /// The mail addresses it names, lower-cased; may be empty.
    pub emails: Vec<String>,
    /// Who issued it: the issuer's organisation, or failing that its
    /// common name; empty when it has neither.
    pub issuer: String,
    /// The end of its validity, as Unix seconds.
    pub not_after: i64,
}

/// Read a certificate.
///
/// Input: the certificate, DER. Returns what it says about itself, or
/// `None` when the bytes are not a certificate.
pub fn certificate_info(der: &[u8]) -> Option<CertificateInfo> {
    let certificate = Certificate::from_der(der).ok()?;
    let tbs = certificate.tbs_certificate();
    let mut emails: Vec<String> = Vec::new();
    let mut add = |email: &str| {
        let email = email.trim().to_lowercase();
        if !email.is_empty() && !emails.contains(&email) {
            emails.push(email);
        }
    };
    let alternative_names = tbs
        .extensions()
        .into_iter()
        .flatten()
        .filter(|extension| extension.extn_id == SUBJECT_ALT_NAME)
        .filter_map(|extension| SubjectAltName::from_der(extension.extn_value.as_bytes()).ok());
    for names in alternative_names {
        for name in names.0 {
            if let GeneralName::Rfc822Name(email) = name {
                add(email.as_str());
            }
        }
    }
    for attribute in tbs.subject().iter_rdn().flat_map(|rdn| rdn.iter()).filter(|a| a.oid == EMAIL_ADDRESS) {
        if let Ok(email) = attribute.value.decode_as::<x509_cert::der::asn1::Ia5StringRef<'_>>() {
            add(email.as_str());
        }
    }
    Some(CertificateInfo {
        emails,
        issuer: issuer_name(&certificate),
        not_after: tbs.validity().not_after.to_unix_duration().as_secs() as i64,
    })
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
                .or_else(|_| value.decode_as::<x509_cert::der::asn1::Ia5StringRef<'_>>().map(|s| s.as_str().to_string()))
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
}
