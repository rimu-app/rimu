//! Asking the Mac whether it trusts a certificate for mail.
//!
//! The one place that judges a certificate chain, for the signature check
//! and for the choice of certificates to encrypt to, so that both keep the
//! same promise: nothing is fetched from the network. A certificate can
//! name addresses to fetch (its issuer's certificate, revocation lists, an
//! OCSP responder), and whoever made it could use those to learn when it is
//! looked at. So missing certificates stay missing and revocation is not
//! asked about.

use core_foundation::base::{CFType, CFTypeRef, TCFType};
use core_foundation::boolean::CFBoolean;
use core_foundation::date::CFDate;
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::string::{CFString, CFStringRef};
use security_framework::certificate::SecCertificate;
use security_framework::policy::SecPolicy;
use security_framework::trust::SecTrust;
use security_framework_sys::base::SecPolicyRef;
use security_framework_sys::certificate::kSecPolicyAppleSMIME;

/// The Unix time of 1 January 2001, where the system's dates start.
const SYSTEM_EPOCH: i64 = 978_307_200;

#[link(name = "Security", kind = "framework")]
extern "C" {
    /// The policy property that lets a certificate whose key usage
    /// includes `digitalSignature` pass (public, `SecPolicy.h`).
    static kSecPolicyKU_DigitalSignature: CFStringRef;
    /// The same for `nonRepudiation`.
    static kSecPolicyKU_NonRepudiation: CFStringRef;
    /// The same for `keyEncipherment`.
    static kSecPolicyKU_KeyEncipherment: CFStringRef;
    /// The same for `keyAgreement`.
    static kSecPolicyKU_KeyAgreement: CFStringRef;

    /// Make a policy from its identifier and, optionally, properties.
    fn SecPolicyCreateWithProperties(policy_identifier: CFTypeRef, properties: CFDictionaryRef) -> SecPolicyRef;
}

/// What a certificate is to be used for in mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum MailUse {
    /// It signed a message.
    Signing,
    /// A message key is encrypted with its key (RSA).
    KeyEncipherment,
    /// A key that wraps a message key is agreed on with its key (elliptic
    /// curves).
    KeyAgreement,
}

/// The system's policy for a certificate used in mail.
///
/// Inputs: the use, and whether the certificate has a Key Usage extension.
/// The policy is the Mac's S/MIME policy (`kSecPolicyAppleSMIME`) made
/// without an address, so it does not compare the address (the caller does;
/// for a signature it says "signed by another address"). Left at its
/// defaults the policy is one for signing and encrypting at once: it
/// refuses a certificate whose key usage is `nonRepudiation` alone, which
/// RFC 8550 section 4.4.2 lets sign, and accepts for a signature one that
/// may only encrypt. Asked for key usages it accepts a certificate with any
/// of them and refuses the others, but also one with no Key Usage extension
/// at all, which may do anything. So the usages that fit the use are asked
/// for exactly when the extension is present. Returns the policy, or `None`
/// when the system does not make one.
pub(crate) fn mail_policy(mail_use: MailUse, has_key_usage: bool) -> Option<SecPolicy> {
    // SAFETY: the framework's constants live as long as the process.
    let usages = unsafe {
        match mail_use {
            MailUse::Signing => vec![kSecPolicyKU_DigitalSignature, kSecPolicyKU_NonRepudiation],
            MailUse::KeyEncipherment => vec![kSecPolicyKU_KeyEncipherment],
            MailUse::KeyAgreement => vec![kSecPolicyKU_KeyAgreement],
        }
    };
    let properties: Option<CFDictionary<CFString, CFType>> = has_key_usage.then(|| {
        let pairs: Vec<(CFString, CFType)> = usages
            .into_iter()
            // SAFETY: as above; the string is retained for the dictionary.
            .map(|usage| (unsafe { CFString::wrap_under_get_rule(usage) }, CFBoolean::true_value().as_CFType()))
            .collect();
        CFDictionary::from_CFType_pairs(&pairs)
    });
    let properties_ref = properties.as_ref().map_or(std::ptr::null(), |properties| properties.as_concrete_TypeRef());
    // SAFETY: the identifier is the framework's own constant, and the
    // properties are null or a dictionary that is live for the call.
    let policy = unsafe { SecPolicyCreateWithProperties(kSecPolicyAppleSMIME.cast(), properties_ref) };
    if policy.is_null() {
        return None;
    }
    // SAFETY: a non-null policy returned by a Create function is owned by
    // the caller.
    Some(unsafe { SecPolicy::wrap_under_create_rule(policy) })
}

/// Judge a certificate chain without the network.
///
/// Inputs: a trust object that has not been evaluated yet, and DER
/// certificates to trust as roots besides the ones this Mac trusts (tests
/// pass their own; the app passes none). Fetching is switched off before
/// anything looks at the chain. This is the one evaluation: it also builds
/// the chain that can be read from the object afterwards. Returns whether
/// the Mac trusts the chain under the object's policy, or `None` when the
/// object could not be set up, in which case nothing was evaluated.
pub(crate) fn trusted_offline(trust: &mut SecTrust, extra_roots: &[Vec<u8>]) -> Option<bool> {
    trust.set_network_fetch_allowed(false).ok()?;
    let roots: Vec<SecCertificate> = extra_roots.iter().filter_map(|der| SecCertificate::from_der(der).ok()).collect();
    if !roots.is_empty() {
        trust.set_anchor_certificates(&roots).ok()?;
        trust.set_trust_anchor_certificates_only(false).ok()?;
    }
    Some(trust.evaluate_with_error().is_ok())
}

/// Whether the Mac trusts a certificate for a use in mail at a time.
///
/// Inputs: the certificate, DER; other certificates that may stand between
/// it and a root, DER, which are only used to build the chain and are not
/// trusted themselves; roots to trust besides the Mac's own, as for
/// [`trusted_offline`]; the use; whether the certificate has a Key Usage
/// extension; and the time, Unix seconds. Returns true when the Mac trusts
/// it, and false when it does not or could not be asked.
pub(crate) fn trusts_certificate(
    certificate: &[u8],
    intermediates: &[Vec<u8>],
    extra_roots: &[Vec<u8>],
    mail_use: MailUse,
    has_key_usage: bool,
    now: i64,
) -> bool {
    let judge = || -> Option<bool> {
        let mut chain = vec![SecCertificate::from_der(certificate).ok()?];
        chain.extend(intermediates.iter().filter_map(|der| SecCertificate::from_der(der).ok()));
        let policy = mail_policy(mail_use, has_key_usage)?;
        let mut trust = SecTrust::create_with_certificates(&chain, &[policy]).ok()?;
        trust.set_trust_verify_date(&CFDate::new((now - SYSTEM_EPOCH) as f64)).ok()?;
        trusted_offline(&mut trust, extra_roots)
    };
    judge().unwrap_or(false)
}
