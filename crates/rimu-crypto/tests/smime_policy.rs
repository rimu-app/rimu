//! What the trust policy of the S/MIME check must keep, whichever policy
//! it is (review finding 3), and the port watcher the offline tests rest
//! on (review finding 8).
//!
//! The samples named `smime-policy-*` are made by
//! `fixtures/make-smime-policy.sh` under an authority of their own; the
//! others by `fixtures/make.sh`. The missing-issuer case is
//! `a_missing_issuer_is_not_fetched` in `signatures.rs`.
//!
//! The `system_mail_policy` tests ask the Security framework directly what
//! its own S/MIME policy says about the same samples, left at its
//! defaults and asked for the two signing key usages. They record why
//! `verify_smime` asks for the two usages exactly when the certificate
//! has a Key Usage extension: at its defaults the policy refuses a
//! certificate whose key usage is `nonRepudiation` alone, which RFC 8550
//! lets sign, and asked for the usages it refuses one with no Key Usage
//! extension, which may do anything. If one of them fails after a system
//! update, the system's policy has changed and the choice is worth
//! another look.

mod support;

use std::net::{Ipv4Addr, TcpListener, TcpStream};
use std::time::{Duration, Instant};

use support::watch_port;

/// A listener on a port the system picked, standing in for another
/// program.
///
/// Returns the listener and its port.
fn some_listener() -> (TcpListener, u16) {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).expect("a free port");
    let port = listener.local_addr().expect("the listener's address").port();
    (listener, port)
}

#[test]
fn a_port_somebody_else_listens_on_cannot_be_watched() {
    let (_other, port) = some_listener();
    let error = watch_port(port).err().expect("the port is taken");
    assert!(error.contains(&format!("cannot listen on 127.0.0.1:{port}")), "{error}");
}

#[test]
fn a_quiet_port_reports_nobody_and_a_connection_is_reported() {
    let (other, port) = some_listener();
    drop(other);
    let watched = watch_port(port).expect("the port is free again");
    assert_eq!(watched.nobody_came(), Ok(()));
    let _visitor = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).expect("a connection");
    // The listener learns of the visitor a moment after `connect` returns.
    let deadline = Instant::now() + Duration::from_secs(5);
    let error = loop {
        match watched.nobody_came() {
            Err(error) => break error,
            Ok(()) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(10)),
            Ok(()) => panic!("the visitor was not reported"),
        }
    };
    assert!(error.contains(&format!("connected to 127.0.0.1:{port}")), "{error}");
    // That visitor was reported; nobody else came.
    assert_eq!(watched.nobody_came(), Ok(()));
}

#[cfg(target_os = "macos")]
mod policy {
    use std::time::Duration;

    use rimu_crypto::{verify_smime, SmimeOutcome};
    use rimu_mime::{signed_message, SignatureKind, SignedMessage};

    use super::support::watch_port;

    const ROOT: &[u8] = include_bytes!("fixtures/smime-ca.der");
    const POLICY_ROOT: &[u8] = include_bytes!("fixtures/smime-policy-ca.der");
    const SIGNED: &[u8] = include_bytes!("fixtures/smime-signed.eml");
    const OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/smime-other-address.eml");
    const ENCRYPT_ONLY: &[u8] = include_bytes!("fixtures/smime-encrypt-only.eml");
    const NO_KEY_USAGE: &[u8] = include_bytes!("fixtures/smime-no-key-usage.eml");
    const NON_REPUDIATION: &[u8] = include_bytes!("fixtures/smime-non-repudiation.eml");
    const REVOCATION: &[u8] = include_bytes!("fixtures/smime-policy-revocation.eml");

    /// The port the revocation sample's certificate names for OCSP.
    const OCSP_PORT: u16 = 47614;
    /// The port the revocation sample's certificate names for its
    /// revocation list.
    const CRL_PORT: u16 = 47615;
    /// How long a fetch by the system's trust service is waited for.
    const WAIT: Duration = Duration::from_millis(2000);

    /// Check a sample S/MIME message with a detached signature.
    ///
    /// Inputs: the raw message and the root to trust besides this Mac's
    /// own. Returns the outcome.
    fn check(raw: &[u8], root: &[u8]) -> Option<SmimeOutcome> {
        match signed_message(raw)? {
            SignedMessage::Detached { kind: SignatureKind::Smime, content, signature } => {
                verify_smime(&signature, Some(&content), &[root.to_vec()])
            }
            SignedMessage::Detached { kind: SignatureKind::Pgp, .. } => panic!("a PGP message"),
            SignedMessage::Opaque { .. } => panic!("an opaque message"),
        }
    }

    #[test]
    fn a_certificate_for_another_address_is_valid_and_names_its_own() {
        // The message says anna@; the certificate is billing@'s. The chain
        // is judged without the sender, so this is a valid signature by
        // another address, not an untrusted one.
        let Some(SmimeOutcome::Valid(signer)) = check(OTHER_ADDRESS, ROOT) else {
            panic!("{:?}", check(OTHER_ADDRESS, ROOT));
        };
        assert_eq!(signer.emails, ["billing@petrova.example".to_string()]);
    }

    #[test]
    fn a_certificate_that_may_only_encrypt_gets_no_valid_mark() {
        assert!(
            matches!(check(ENCRYPT_ONLY, ROOT), Some(SmimeOutcome::Untrusted(_))),
            "{:?}",
            check(ENCRYPT_ONLY, ROOT)
        );
    }

    #[test]
    fn non_repudiation_alone_signs_mail() {
        assert!(
            matches!(check(NON_REPUDIATION, ROOT), Some(SmimeOutcome::Valid(_))),
            "{:?}",
            check(NON_REPUDIATION, ROOT)
        );
    }

    #[test]
    fn a_certificate_without_key_usage_signs_mail() {
        assert!(matches!(check(NO_KEY_USAGE, ROOT), Some(SmimeOutcome::Valid(_))), "{:?}", check(NO_KEY_USAGE, ROOT));
    }

    #[test]
    fn the_test_roots_are_not_each_others() {
        // Each authority vouches only for its own samples, and neither is
        // trusted by this Mac.
        assert!(matches!(check(SIGNED, POLICY_ROOT), Some(SmimeOutcome::Untrusted(_))));
        assert!(matches!(check(REVOCATION, ROOT), Some(SmimeOutcome::Untrusted(_))));
    }

    #[test]
    fn nobody_is_asked_whether_a_certificate_was_revoked() {
        // The certificate names an OCSP responder on 127.0.0.1:47614 and a
        // revocation list on 127.0.0.1:47615. Listen on both: the
        // signature holds and nobody may come.
        let ocsp = watch_port(OCSP_PORT).unwrap_or_else(|error| panic!("{error}"));
        let list = watch_port(CRL_PORT).unwrap_or_else(|error| panic!("{error}"));
        let Some(SmimeOutcome::Valid(signer)) = check(REVOCATION, POLICY_ROOT) else {
            panic!("{:?}", check(REVOCATION, POLICY_ROOT));
        };
        assert_eq!(signer.issuer, "Rimu Policy Test CA");
        // A fetch would be made by the system's trust service a moment later.
        std::thread::sleep(WAIT);
        assert_eq!(ocsp.nobody_came(), Ok(()), "something asked the OCSP responder");
        assert_eq!(list.nobody_came(), Ok(()), "something fetched the revocation list");
    }
}

#[cfg(target_os = "macos")]
mod system_mail_policy {
    use core_foundation::base::{CFType, CFTypeRef, TCFType};
    use core_foundation::boolean::CFBoolean;
    use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
    use core_foundation::string::{CFString, CFStringRef};
    use rimu_mime::{signed_message, SignatureKind, SignedMessage};
    use security_framework::certificate::SecCertificate;
    use security_framework::cms::CMSDecoder;
    use security_framework::policy::SecPolicy;
    use security_framework::trust::SecTrust;
    use security_framework_sys::base::SecPolicyRef;
    use security_framework_sys::certificate::kSecPolicyAppleSMIME;

    const ROOT: &[u8] = include_bytes!("fixtures/smime-ca.der");
    const SIGNED: &[u8] = include_bytes!("fixtures/smime-signed.eml");
    const OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/smime-other-address.eml");
    const ENCRYPT_ONLY: &[u8] = include_bytes!("fixtures/smime-encrypt-only.eml");
    const NO_KEY_USAGE: &[u8] = include_bytes!("fixtures/smime-no-key-usage.eml");
    const NON_REPUDIATION: &[u8] = include_bytes!("fixtures/smime-non-repudiation.eml");
    const WEB_CERTIFICATE: &[u8] = include_bytes!("fixtures/smime-web-certificate.eml");

    /// The Security framework's "key usage is not right for this policy"
    /// (`errSecInvalidKeyUsageForPolicy`).
    const INVALID_KEY_USAGE: isize = -67608;
    /// The Security framework's "extended key usage is not right for this
    /// policy" (`errSecInvalidExtendedKeyUsage`).
    const INVALID_EXTENDED_KEY_USAGE: isize = -67609;

    #[link(name = "Security", kind = "framework")]
    extern "C" {
        /// The key of a policy's properties that carries the name to
        /// match: for the S/MIME policy, the mail address.
        static kSecPolicyName: CFStringRef;

        /// The policy property that lets `digitalSignature` pass.
        static kSecPolicyKU_DigitalSignature: CFStringRef;
        /// The policy property that lets `nonRepudiation` pass.
        static kSecPolicyKU_NonRepudiation: CFStringRef;

        /// Make a policy from its identifier and, optionally, properties.
        fn SecPolicyCreateWithProperties(policy_identifier: CFTypeRef, properties: CFDictionaryRef) -> SecPolicyRef;
    }

    /// The rules a chain is judged by in these tests.
    #[derive(Debug, Clone, Copy)]
    enum Policy<'a> {
        /// Basic X.509, what `verify_smime` uses.
        BasicX509,
        /// The system's S/MIME policy with no address supplied.
        Mail,
        /// The same, asked for the `digitalSignature` and
        /// `nonRepudiation` key usages: what `verify_smime` uses for a
        /// certificate that has a Key Usage extension.
        MailSigning,
        /// The system's S/MIME policy for one address.
        MailFor(&'a str),
    }

    /// Make the system's S/MIME policy.
    ///
    /// Inputs: the address the certificate must name, or `None` to leave
    /// the address out of the policy, and whether to ask for the two
    /// signing key usages. Returns the policy.
    fn mail_policy(address: Option<&str>, signing: bool) -> SecPolicy {
        let mut pairs: Vec<(CFString, CFType)> = Vec::new();
        if let Some(address) = address {
            // SAFETY: the framework's constant lives as long as the process.
            pairs.push((unsafe { CFString::wrap_under_get_rule(kSecPolicyName) }, CFString::new(address).as_CFType()));
        }
        if signing {
            // SAFETY: the framework's constants live as long as the process.
            let usages = unsafe {
                [
                    CFString::wrap_under_get_rule(kSecPolicyKU_DigitalSignature),
                    CFString::wrap_under_get_rule(kSecPolicyKU_NonRepudiation),
                ]
            };
            pairs.extend(usages.map(|usage| (usage, CFBoolean::true_value().as_CFType())));
        }
        let properties: Option<CFDictionary<CFString, CFType>> =
            (!pairs.is_empty()).then(|| CFDictionary::from_CFType_pairs(&pairs));
        let properties_ref =
            properties.as_ref().map_or(std::ptr::null(), |properties| properties.as_concrete_TypeRef());
        // SAFETY: the identifier is the framework's own constant, and the
        // properties are null or a dictionary that is live for the call.
        let policy = unsafe { SecPolicyCreateWithProperties(kSecPolicyAppleSMIME.cast(), properties_ref) };
        assert!(!policy.is_null(), "no S/MIME policy");
        // SAFETY: a non-null policy returned by a Create function is owned
        // by the caller.
        unsafe { SecPolicy::wrap_under_create_rule(policy) }
    }

    /// Judge a sample's signing certificate by a policy, the way
    /// `verify_smime` sets the evaluation up: fetching switched off, the
    /// samples' root trusted on this trust object only, one evaluation.
    ///
    /// Inputs: the raw message (detached signature) and the policy.
    /// Returns `Ok` when the system trusts the certificate under the
    /// policy, otherwise the framework's error code.
    fn judged(raw: &[u8], policy: Policy<'_>) -> Result<(), isize> {
        let signature = match signed_message(raw) {
            Some(SignedMessage::Detached { kind: SignatureKind::Smime, signature, .. }) => signature,
            Some(SignedMessage::Detached { kind: SignatureKind::Pgp, .. }) => panic!("a PGP message"),
            Some(SignedMessage::Opaque { .. }) => panic!("an opaque message"),
            None => panic!("not a signed message"),
        };
        let decoder = CMSDecoder::create().expect("a decoder");
        decoder.update_message(&signature).expect("CMS");
        decoder.finalize_message().expect("CMS");
        // The samples carry the signer's certificate and no other.
        let certificates = decoder.get_all_certs().expect("certificates");
        assert_eq!(certificates.len(), 1);
        let policy = match policy {
            Policy::BasicX509 => SecPolicy::create_x509(),
            Policy::Mail => mail_policy(None, false),
            Policy::MailSigning => mail_policy(None, true),
            Policy::MailFor(address) => mail_policy(Some(address), false),
        };
        let mut trust = SecTrust::create_with_certificates(&certificates, &[policy]).expect("a trust object");
        trust.set_network_fetch_allowed(false).expect("fetching switched off");
        trust.set_anchor_certificates(&[SecCertificate::from_der(ROOT).expect("the root")]).expect("the root set");
        trust.evaluate_with_error().map_err(|error| error.code())
    }

    #[test]
    fn at_its_defaults_it_refuses_non_repudiation_alone_and_asked_for_signing_accepts_it() {
        // RFC 8550, section 4.4.2: nonRepudiation alone may sign mail.
        assert_eq!(judged(NON_REPUDIATION, Policy::Mail), Err(INVALID_KEY_USAGE));
        assert_eq!(judged(NON_REPUDIATION, Policy::MailSigning), Ok(()));
        assert_eq!(judged(NON_REPUDIATION, Policy::BasicX509), Ok(()));
    }

    #[test]
    fn at_its_defaults_it_accepts_a_certificate_that_may_only_encrypt_and_asked_for_signing_refuses_it() {
        assert_eq!(judged(ENCRYPT_ONLY, Policy::Mail), Ok(()));
        assert_eq!(judged(ENCRYPT_ONLY, Policy::MailSigning), Err(INVALID_KEY_USAGE));
    }

    #[test]
    fn asked_for_signing_it_refuses_a_certificate_without_key_usage_which_is_why_the_defaults_are_used_for_one() {
        // No Key Usage extension means no limit (RFC 5280, 4.2.1.3).
        assert_eq!(judged(NO_KEY_USAGE, Policy::Mail), Ok(()));
        assert_eq!(judged(NO_KEY_USAGE, Policy::MailSigning), Err(INVALID_KEY_USAGE));
    }

    #[test]
    fn asked_for_signing_it_agrees_with_the_defaults_on_the_rest() {
        assert_eq!(judged(SIGNED, Policy::MailSigning), Ok(()));
        // Refused either way; which of its two faults is named differs.
        assert!(judged(WEB_CERTIFICATE, Policy::MailSigning).is_err());
        // The certificate is billing@'s: the address is not the policy's
        // question, so "signed by another address" stays Rimu's to say.
        assert_eq!(judged(OTHER_ADDRESS, Policy::MailSigning), Ok(()));
    }

    #[test]
    fn it_looks_at_the_address_only_when_given_one() {
        // The certificate is billing@'s.
        assert_eq!(judged(OTHER_ADDRESS, Policy::Mail), Ok(()));
        assert_eq!(judged(OTHER_ADDRESS, Policy::MailFor("billing@petrova.example")), Ok(()));
        assert!(judged(OTHER_ADDRESS, Policy::MailFor("anna@petrova.example")).is_err());
    }

    #[test]
    fn it_agrees_with_rimu_on_the_other_samples() {
        assert_eq!(judged(SIGNED, Policy::Mail), Ok(()));
        assert_eq!(judged(NO_KEY_USAGE, Policy::Mail), Ok(()));
        assert_eq!(judged(WEB_CERTIFICATE, Policy::Mail), Err(INVALID_EXTENDED_KEY_USAGE));
        // Basic X.509 knows nothing of mail: the web check is Rimu's own.
        assert_eq!(judged(WEB_CERTIFICATE, Policy::BasicX509), Ok(()));
    }
}
