//! Checking S/MIME signatures (CMS signed data, RFC 5652 and RFC 8551).
//!
//! On macOS the work is done by the Security framework: it decodes the CMS
//! object, checks the signature and builds the certificate chain against
//! the roots this Mac trusts. Other systems have no backend yet and get
//! `None` from every function here, as for mail that is not signed.
//!
//! No check here reaches the network. A certificate can name addresses to
//! fetch (its issuer's certificate, revocation lists, an OCSP responder),
//! and a sender who makes their own certificate could use those to learn
//! when a message is opened; so missing certificates are never fetched and
//! revocation is not asked about.

/// The certificate that made a signature.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmimeSigner {
    /// The mail addresses the certificate names, lower-cased; may be empty.
    pub emails: Vec<String>,
    /// A short name for the certificate's holder (usually its common
    /// name), for a certificate that names no address.
    pub name: String,
    /// Who issued the certificate: the issuer's organisation, or failing
    /// that its common name; empty when it has neither.
    pub issuer: String,
    /// The end of the certificate's validity, as Unix seconds.
    pub not_after: i64,
    /// The certificate itself, DER.
    pub certificate: Vec<u8>,
}

/// What checking an S/MIME signature found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SmimeOutcome {
    /// The signature fits the content and the certificate is in date, made
    /// for mail and issued under a root this Mac trusts.
    Valid(SmimeSigner),
    /// The signature does not fit the content: one of the two was changed.
    Invalid,
    /// The signature fits; the certificate's validity has ended.
    Expired(SmimeSigner),
    /// The signature fits; the certificate does not chain to a root this
    /// Mac trusts, or is not a certificate for signing mail.
    Untrusted(SmimeSigner),
}

#[cfg(target_os = "macos")]
pub use apple::{smime_content, verify_smime};

#[cfg(not(target_os = "macos"))]
pub use unsupported::{smime_content, verify_smime};

#[cfg(target_os = "macos")]
mod apple {
    use std::time::{SystemTime, UNIX_EPOCH};

    use core_foundation::array::CFArray;
    use core_foundation::base::TCFType;
    use security_framework::certificate::SecCertificate;
    use security_framework::cms::CMSDecoder;
    use security_framework::policy::SecPolicy;
    use security_framework::trust::SecTrust;
    use security_framework_sys::base::errSecSuccess;
    use security_framework_sys::trust::SecTrustRef;
    use security_framework_sys::cms::{CMSDecoderCopySignerStatus, CMSSignerStatus};
    use x509_cert::der::asn1::BitString;
    use x509_cert::der::oid::ObjectIdentifier;
    use x509_cert::der::Decode;
    use x509_cert::Certificate;

    use crate::certificate::issuer_name;

    use super::{SmimeOutcome, SmimeSigner};

    /// The largest CMS object read, in bytes: mail is at most tens of
    /// megabytes, and an opaque-signed message carries its whole body.
    const MAX_CMS_BYTES: usize = 64 * 1024 * 1024;

    /// The key usage extension.
    const KEY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.15");
    /// The extended key usage extension.
    const EXTENDED_KEY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.37");
    /// "Any" extended key usage.
    const ANY_USAGE: ObjectIdentifier = ObjectIdentifier::new_unwrap("2.5.29.37.0");
    /// The "mail protection" extended key usage.
    const EMAIL_PROTECTION: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.3.6.1.5.5.7.3.4");

    /// Decode a CMS object.
    ///
    /// Inputs: the DER object and, for a detached signature, the content it
    /// was made over. Returns the decoder with the whole object read, or
    /// `None` when the bytes are too many or are not CMS.
    fn decode(cms: &[u8], detached: Option<&[u8]>) -> Option<CMSDecoder> {
        if cms.len() > MAX_CMS_BYTES {
            return None;
        }
        let decoder = CMSDecoder::create().ok()?;
        decoder.update_message(cms).ok()?;
        decoder.finalize_message().ok()?;
        if let Some(content) = detached {
            decoder.set_detached_content(content).ok()?;
        }
        Some(decoder)
    }

    /// The content inside an opaque-signed S/MIME object.
    ///
    /// Input: the DER CMS object of an `application/pkcs7-mime;
    /// smime-type=signed-data` part. Returns the content, a MIME entity
    /// with its own header, or `None` when the bytes are not CMS signed
    /// data with content inside (encrypted data gives `None` too). The
    /// signature is not checked here: see [`verify_smime`].
    pub fn smime_content(cms: &[u8]) -> Option<Vec<u8>> {
        let decoder = decode(cms, None)?;
        if decoder.is_content_encrypted().ok()? || decoder.get_num_signers().ok()? == 0 {
            return None;
        }
        decoder.get_content().ok().filter(|content| !content.is_empty())
    }

    /// The state of a message's first signature, with its certificate
    /// chain not judged yet.
    ///
    /// Input: a decoder that has read the whole object (and has been given
    /// the detached content, if any). The signature itself is checked
    /// here; the trust object comes back unevaluated, so the caller can
    /// forbid network use before anything looks at the chain. Returns the
    /// signer's state and the trust object, or `None` when the framework
    /// reports an error or hands back no trust object (as it does for a
    /// signature whose content is missing).
    fn first_signer(decoder: &CMSDecoder) -> Option<(CMSSignerStatus, SecTrust)> {
        let policies = CFArray::from_CFTypes(&[SecPolicy::create_x509()]);
        let mut signer_status = CMSSignerStatus::kCMSSignerUnsigned;
        let mut trust: SecTrustRef = std::ptr::null_mut();
        // SAFETY: the decoder and the policy array are live for the call,
        // and the two out-pointers are valid for writing. No evaluation is
        // asked for, and no verification result.
        let status = unsafe {
            CMSDecoderCopySignerStatus(
                decoder.as_concrete_TypeRef(),
                0,
                policies.as_CFTypeRef(),
                false.into(),
                &mut signer_status,
                &mut trust,
                std::ptr::null_mut(),
            )
        };
        if trust.is_null() {
            return None;
        }
        // SAFETY: a non-null trust object returned by a Copy function is
        // owned by the caller.
        let trust = unsafe { SecTrust::wrap_under_create_rule(trust) };
        (status == errSecSuccess).then_some((signer_status, trust))
    }

    /// Check an S/MIME signature.
    ///
    /// Inputs: the DER CMS object; for a detached signature
    /// (`multipart/signed`) the signed bytes exactly as signed, for an
    /// opaque one `None`; and DER certificates to trust as roots besides
    /// the ones this Mac trusts (tests pass their own root; the app passes
    /// none). Only the first signer is looked at. Returns `None` when the
    /// bytes are not CMS signed data, the content the signature was made
    /// over is missing, or the signer's certificate cannot be read;
    /// otherwise, in this order: [`SmimeOutcome::Invalid`] when the
    /// signature does not fit, [`SmimeOutcome::Expired`] when the
    /// certificate's validity has ended, [`SmimeOutcome::Untrusted`] when
    /// its chain does not end in a trusted root or the certificate is not
    /// one for signing mail (see [`allows_signing_mail`]), and
    /// [`SmimeOutcome::Valid`]. Whether the certificate belongs to the
    /// sender is the caller's question: compare [`SmimeSigner::emails`]
    /// with `From`. Nothing is fetched from the network (fetching is
    /// switched off before the chain is first looked at) and revocation is
    /// not checked.
    pub fn verify_smime(cms: &[u8], detached: Option<&[u8]>, extra_roots: &[Vec<u8>]) -> Option<SmimeOutcome> {
        let decoder = decode(cms, detached)?;
        if decoder.get_num_signers().ok()? == 0 {
            return None;
        }
        let (signer_status, mut trust) = first_signer(&decoder)?;
        match signer_status {
            CMSSignerStatus::kCMSSignerValid | CMSSignerStatus::kCMSSignerInvalidCert => {}
            CMSSignerStatus::kCMSSignerInvalidSignature => return Some(SmimeOutcome::Invalid),
            CMSSignerStatus::kCMSSignerUnsigned
            | CMSSignerStatus::kCMSSignerNeedsDetachedContent
            | CMSSignerStatus::kCMSSignerInvalidIndex => return None,
        }
        trust.set_network_fetch_allowed(false).ok()?;
        let roots: Vec<SecCertificate> = extra_roots.iter().filter_map(|der| SecCertificate::from_der(der).ok()).collect();
        if !roots.is_empty() {
            trust.set_anchor_certificates(&roots).ok()?;
            trust.set_trust_anchor_certificates_only(false).ok()?;
        }
        // The one evaluation: it also builds the chain the leaf is read from.
        let trusted = trust.evaluate_with_error().is_ok();
        let leaf = trust.chain().into_iter().next()?;
        let der = leaf.to_der();
        let parsed = Certificate::from_der(&der).ok()?;
        // The subject and the alternative names may both carry an address.
        let mut emails: Vec<String> = Vec::new();
        for email in leaf.email_addresses().unwrap_or_default() {
            let email = email.trim().to_lowercase();
            if !email.is_empty() && !emails.contains(&email) {
                emails.push(email);
            }
        }
        let signer = SmimeSigner {
            emails,
            name: leaf.subject_summary(),
            issuer: issuer_name(&parsed),
            not_after: parsed.tbs_certificate().validity().not_after.to_unix_duration().as_secs() as i64,
            certificate: der,
        };
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
        if now >= signer.not_after {
            return Some(SmimeOutcome::Expired(signer));
        }
        if trusted && allows_signing_mail(&parsed) {
            Some(SmimeOutcome::Valid(signer))
        } else {
            Some(SmimeOutcome::Untrusted(signer))
        }
    }

    /// Whether a certificate may be used to sign mail.
    ///
    /// Input: the certificate. Two extensions can limit it. Extended key
    /// usage: none means no limit; otherwise it must list mail protection
    /// or "any" (a web server's certificate does not). Key usage: none
    /// means no limit; otherwise it must allow `digitalSignature` or
    /// `nonRepudiation` (RFC 8550, section 4.4.2), so a certificate made
    /// only for encrypting to its holder signs nothing. Returns false too
    /// when an extension that is present cannot be read.
    fn allows_signing_mail(certificate: &Certificate) -> bool {
        let Some(extensions) = certificate.tbs_certificate().extensions() else {
            return true;
        };
        let extension = |id: ObjectIdentifier| extensions.iter().find(|extension| extension.extn_id == id);
        let for_mail = extension(EXTENDED_KEY_USAGE).is_none_or(|extension| {
            Vec::<ObjectIdentifier>::from_der(extension.extn_value.as_bytes())
                .is_ok_and(|usages| usages.iter().any(|usage| *usage == EMAIL_PROTECTION || *usage == ANY_USAGE))
        });
        let for_signing = extension(KEY_USAGE).is_none_or(|extension| {
            // Bit 0 is digitalSignature and bit 1 nonRepudiation; DER
            // numbers the bits of a bit string from the top of its first
            // byte.
            BitString::from_der(extension.extn_value.as_bytes())
                .is_ok_and(|bits| bits.raw_bytes().first().is_some_and(|first| first & 0b1100_0000 != 0))
        });
        for_mail && for_signing
    }
}

#[cfg(not(target_os = "macos"))]
mod unsupported {
    use super::SmimeOutcome;

    /// The content inside an opaque-signed S/MIME object.
    ///
    /// Input: the DER CMS object. Returns `None`: this system has no S/MIME
    /// backend yet.
    pub fn smime_content(_cms: &[u8]) -> Option<Vec<u8>> {
        None
    }

    /// Check an S/MIME signature.
    ///
    /// Inputs: the CMS object, the detached content if any, and extra
    /// roots. Returns `None`: this system has no S/MIME backend yet.
    pub fn verify_smime(_cms: &[u8], _detached: Option<&[u8]>, _extra_roots: &[Vec<u8>]) -> Option<SmimeOutcome> {
        None
    }
}
