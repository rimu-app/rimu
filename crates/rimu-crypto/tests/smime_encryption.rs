//! Encrypting mail with S/MIME to the certificates in `tests/fixtures`, and
//! opening it again: with Rimu's own reader and, on request, with OpenSSL.
//! Also which certificates mail may be encrypted to.
//!
//! The certificates named `smime-recipient-*` are made by
//! `fixtures/make-smime-recipients.sh`; the reader's by `fixtures/make.sh`.
//! The `rsa` crate stands in for the Keychain's private key.

#[cfg(target_os = "macos")]
mod support;

use rimu_crypto::{
    check_smime_recipient, decrypt_smime, encrypt_smime, is_smime_encrypted, KeyWrap, SmimeDecryption,
    SmimeEncryptError, SmimeIdentity, SmimeOpened, SmimeUnusable,
};
use rsa::pkcs8::DecodePrivateKey;
use rsa::Pkcs1v15Encrypt;
use zeroize::Zeroizing;

/// What the tests encrypt.
const CONTENT: &[u8] = b"Content-Type: text/plain; charset=utf-8\r\n\r\nThe door code is 4471.\r\n";

const READER: &[u8] = include_bytes!("fixtures/smime-reader.der");
const READER_KEY: &[u8] = include_bytes!("fixtures/smime-reader.key.der");
const RSA: &[u8] = include_bytes!("fixtures/smime-recipient-rsa.der");
const RSA_KEY: &[u8] = include_bytes!("fixtures/smime-recipient-rsa.key.der");
const P256: &[u8] = include_bytes!("fixtures/smime-recipient-p256.der");
const P384: &[u8] = include_bytes!("fixtures/smime-recipient-p384.der");
const P521: &[u8] = include_bytes!("fixtures/smime-recipient-p521.der");
const P256_SIGNS: &[u8] = include_bytes!("fixtures/smime-recipient-p256-signs.der");
const WEB: &[u8] = include_bytes!("fixtures/smime-recipient-web.der");
const SHORT: &[u8] = include_bytes!("fixtures/smime-recipient-short.der");
/// An RSA certificate that may only sign.
const SIGNS: &[u8] = include_bytes!("fixtures/smime-signer-ok.der");

/// The root the `smime-recipient-*` certificates are issued under.
const ROOT: &[u8] = include_bytes!("fixtures/smime-recipient-ca.der");

/// 1 January 2027, inside the validity of every certificate above.
const NOW: i64 = 1_798_761_600;

/// A certificate with an RSA private key held in memory.
struct TestIdentity {
    /// The certificate, DER.
    certificate: Vec<u8>,
    /// Its private key.
    key: rsa::PrivateKey,
}

impl TestIdentity {
    /// Put a certificate and its private key (PKCS #8, DER) together.
    fn new(certificate: &[u8], key: &[u8]) -> Self {
        Self { certificate: certificate.to_vec(), key: rsa::PrivateKey::from_pkcs8_der(key).unwrap() }
    }
}

impl SmimeIdentity for TestIdentity {
    /// The certificate it was made with.
    fn certificate(&self) -> &[u8] {
        &self.certificate
    }

    /// Unwrap a message key with the key in memory. Fails the test when it
    /// is wrapped in another way than Rimu wraps for RSA keys.
    fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        assert_eq!(wrap, KeyWrap::Pkcs1);
        self.key.decrypt(Pkcs1v15Encrypt, wrapped).ok().map(Zeroizing::new)
    }
}

/// The reader's identity.
fn reader() -> TestIdentity {
    TestIdentity::new(READER, READER_KEY)
}

/// Copies of some certificates, as the functions take them.
fn list(certificates: &[&[u8]]) -> Vec<Vec<u8>> {
    certificates.iter().map(|der| der.to_vec()).collect()
}

/// Whether mail may be encrypted to a certificate at [`NOW`], with the test
/// root trusted.
fn check(certificate: &[u8]) -> Result<(), SmimeUnusable> {
    check_smime_recipient(certificate, &[], &list(&[ROOT]), NOW)
}

#[test]
fn everyone_it_is_for_opens_it() {
    let cms = encrypt_smime(CONTENT, &list(&[RSA, P256, P384, READER])).unwrap();
    assert!(is_smime_encrypted(&cms));
    assert!(!cms.windows(4).any(|window| window == b"4471"));
    let bo = TestIdentity::new(RSA, RSA_KEY);
    for identity in [&bo, &reader()] {
        assert_eq!(
            decrypt_smime(&cms, &[identity]),
            SmimeDecryption::Opened(SmimeOpened {
                content: CONTENT.to_vec(),
                certificate: identity.certificate.clone(),
                authenticated: false,
            })
        );
    }
    let for_bo = encrypt_smime(CONTENT, &list(&[RSA])).unwrap();
    assert_eq!(decrypt_smime(&for_bo, &[&reader()]), SmimeDecryption::NoKey);
}

#[test]
fn only_mail_to_an_rsa_key_can_be_opened_here() {
    assert!(rimu_crypto::opens_smime(RSA) && rimu_crypto::opens_smime(READER));
    for certificate in [P256, P384, P521, b"not a certificate"] {
        assert!(!rimu_crypto::opens_smime(certificate));
    }
}

#[test]
fn content_of_any_length_comes_back_whole() {
    for len in [0, 1, 15, 16, 17, 70_000] {
        let content = vec![b'x'; len];
        let cms = encrypt_smime(&content, &list(&[READER])).unwrap();
        let SmimeDecryption::Opened(opened) = decrypt_smime(&cms, &[&reader()]) else { panic!("{len}") };
        assert_eq!(opened.content, content, "{len}");
    }
}

#[test]
fn every_message_has_a_key_of_its_own() {
    let certificates = list(&[READER]);
    let (one, other) = (encrypt_smime(CONTENT, &certificates).unwrap(), encrypt_smime(CONTENT, &certificates).unwrap());
    // The encrypted content stands at the end.
    assert_ne!(one[one.len() - 64..], other[other.len() - 64..]);
}

#[test]
fn a_changed_message_does_not_come_back() {
    let cms = encrypt_smime(CONTENT, &list(&[READER])).unwrap();
    // One bit in the second block from the end changes the padding in the
    // last one, which is what CBC can notice.
    let mut changed = cms.clone();
    let at = changed.len() - 17;
    changed[at] ^= 0x40;
    assert_eq!(decrypt_smime(&changed, &[&reader()]), SmimeDecryption::Damaged);
    // The wrapped key: the first long byte string of the message.
    let mut changed = cms.clone();
    let wrapped = cms.windows(4).position(|window| window == [0x04, 0x82, 0x01, 0x00]).unwrap();
    changed[wrapped + 100] ^= 0x01;
    assert_eq!(decrypt_smime(&changed, &[&reader()]), SmimeDecryption::Damaged);
    assert_eq!(decrypt_smime(&cms[..cms.len() - 16], &[&reader()]), SmimeDecryption::Damaged);
}

#[test]
fn a_certificate_in_the_list_twice_gets_one_entry() {
    let once = encrypt_smime(CONTENT, &list(&[READER, RSA])).unwrap();
    let twice = encrypt_smime(CONTENT, &list(&[READER, RSA, READER])).unwrap();
    assert_eq!(once.len(), twice.len());
}

#[test]
fn a_certificate_that_cannot_be_encrypted_to_stops_the_message() {
    let unusable: [(&[u8], SmimeUnusable); 6] = [
        (b"not a certificate", SmimeUnusable::NotACertificate),
        (SIGNS, SmimeUnusable::NotForEncrypting),
        (P256_SIGNS, SmimeUnusable::NotForEncrypting),
        (WEB, SmimeUnusable::NotForEncrypting),
        (P521, SmimeUnusable::UnsupportedKey),
        (SHORT, SmimeUnusable::UnsupportedKey),
    ];
    for (certificate, reason) in unusable {
        assert_eq!(
            encrypt_smime(CONTENT, &list(&[READER, RSA, certificate, P256])),
            Err(SmimeEncryptError::CertificateNotUsable { index: 2, reason })
        );
    }
    assert_eq!(encrypt_smime(CONTENT, &[]), Err(SmimeEncryptError::NoCertificates));
}

#[test]
fn a_certificate_is_judged_by_its_dates_and_what_it_says_it_is_for() {
    // The bounds: the first second counts, the last does not.
    let info = rimu_crypto::certificate_info(RSA).unwrap();
    let at = |now| check_smime_recipient(RSA, &[], &list(&[ROOT]), now);
    assert_eq!(at(info.not_before - 1), Err(SmimeUnusable::NotYetValid));
    assert_eq!(at(info.not_after), Err(SmimeUnusable::Expired));

    assert_eq!(check(b"not a certificate"), Err(SmimeUnusable::NotACertificate));
    for certificate in [SIGNS, P256_SIGNS, WEB] {
        assert_eq!(check(certificate), Err(SmimeUnusable::NotForEncrypting));
    }
    for certificate in [P521, SHORT] {
        assert_eq!(check(certificate), Err(SmimeUnusable::UnsupportedKey));
    }
}

#[cfg(target_os = "macos")]
mod trust {
    use std::time::Duration;

    use super::support::watch_port;
    use super::*;

    /// A certificate whose extended key usage is "any".
    const ANY: &[u8] = include_bytes!("fixtures/smime-recipient-any.der");
    /// A certificate issued by [`INTERMEDIATE`].
    const CHAINED: &[u8] = include_bytes!("fixtures/smime-recipient-chained.der");
    /// The authority between the root and [`CHAINED`].
    const INTERMEDIATE: &[u8] = include_bytes!("fixtures/smime-recipient-intermediate.der");
    /// The root the reader's certificate is issued under.
    const READER_ROOT: &[u8] = include_bytes!("fixtures/smime-ca.der");

    /// The ports [`CHAINED`] names: for its issuer's certificate, for OCSP
    /// and for the revocation list.
    const PORTS: [u16; 3] = [47616, 47617, 47618];
    /// How long a fetch by the system's trust service is waited for.
    const WAIT: Duration = Duration::from_millis(2000);

    #[test]
    fn a_trusted_certificate_for_encrypting_is_good() {
        // Without any limits, and on the two curves.
        for (name, certificate) in [("rsa", RSA), ("p256", P256), ("p384", P384)] {
            assert_eq!(check(certificate), Ok(()), "{name}");
        }
        // For signing and encrypting at once.
        assert_eq!(check_smime_recipient(READER, &[], &list(&[READER_ROOT]), NOW), Ok(()));
        // The whole of its validity counts, not the moment of the test.
        let info = rimu_crypto::certificate_info(RSA).unwrap();
        for now in [info.not_before, info.not_after - 1] {
            assert_eq!(check_smime_recipient(RSA, &[], &list(&[ROOT]), now), Ok(()), "{now}");
        }
    }

    #[test]
    fn a_certificate_this_mac_does_not_trust_is_refused() {
        assert_eq!(check_smime_recipient(RSA, &[], &[], NOW), Err(SmimeUnusable::NotTrusted));
        assert_eq!(check_smime_recipient(RSA, &[], &list(&[READER_ROOT]), NOW), Err(SmimeUnusable::NotTrusted));
        // Being passed along does not make a root trusted.
        assert_eq!(check_smime_recipient(RSA, &list(&[ROOT]), &[], NOW), Err(SmimeUnusable::NotTrusted));
    }

    #[test]
    fn the_mac_wants_mail_named_in_the_extended_key_usage() {
        // Rimu's own reading lets "any" pass; the system's mail policy does
        // not. A system update that changes this makes the certificate good.
        assert!(encrypt_smime(CONTENT, &list(&[ANY])).is_ok());
        assert_eq!(check(ANY), Err(SmimeUnusable::NotTrusted));
    }

    #[test]
    fn nothing_is_fetched_to_judge_a_certificate() {
        // The certificate names three addresses on this machine. Listen on
        // each: nobody may come, neither for the missing issuer nor to ask
        // about revocation once the issuer is at hand.
        let watched = PORTS.map(|port| watch_port(port).unwrap_or_else(|error| panic!("{error}")));
        assert_eq!(check(CHAINED), Err(SmimeUnusable::NotTrusted));
        assert_eq!(check_smime_recipient(CHAINED, &list(&[INTERMEDIATE]), &list(&[ROOT]), NOW), Ok(()));
        // A fetch would be made by the system's trust service a moment later.
        std::thread::sleep(WAIT);
        for port in &watched {
            assert_eq!(port.nobody_came(), Ok(()));
        }
    }
}

/// OpenSSL opens what Rimu encrypts, with each kind of key. Run with
/// `cargo test -p rimu-crypto --test smime_encryption -- --ignored`.
#[test]
#[ignore = "needs OpenSSL on the PATH"]
fn openssl_opens_it() {
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;

    let directory = std::env::temp_dir().join(format!("rimu-openssl-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o700)).unwrap();
    let path = |name: &str| directory.join(name).to_str().unwrap().to_string();
    let recipients: [(&str, &[u8], &[u8]); 4] = [
        ("reader", READER, READER_KEY),
        ("rsa", RSA, RSA_KEY),
        ("p256", P256, include_bytes!("fixtures/smime-recipient-p256.key.der")),
        ("p384", P384, include_bytes!("fixtures/smime-recipient-p384.key.der")),
    ];
    std::fs::write(path("mail.p7m"), encrypt_smime(CONTENT, &recipients.map(|(_, der, _)| der.to_vec())).unwrap())
        .unwrap();
    let outputs = recipients.map(|(name, certificate, key)| {
        std::fs::write(path("certificate.der"), certificate).unwrap();
        std::fs::write(path("key.der"), key).unwrap();
        let output = Command::new("openssl")
            .args(["cms", "-decrypt", "-binary", "-inform", "DER", "-in", &path("mail.p7m")])
            .args(["-recip", &path("certificate.der"), "-inkey", &path("key.der"), "-keyform", "DER"])
            .output();
        (name, output)
    });
    std::fs::remove_dir_all(&directory).unwrap();
    for (name, output) in outputs {
        let output = output.unwrap();
        assert!(output.status.success(), "{name}: {}", String::from_utf8_lossy(&output.stderr));
        assert_eq!(output.stdout, CONTENT, "{name}");
    }
}
