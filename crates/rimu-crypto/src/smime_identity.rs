//! The user's S/MIME identities: certificates in the Keychain that have
//! their private key there too.
//!
//! Rimu never holds such a private key. The Keychain keeps it (or a smart
//! card does, which the Keychain shows the same way) and does the one
//! operation asked of it: unwrapping a message key. The first time, macOS
//! asks the user whether Rimu may use the key. Other systems have no
//! backend yet and list no identities.

use zeroize::Zeroizing;

use crate::smime_decrypt::{KeyWrap, SmimeIdentity};

/// A certificate in the Keychain whose private key is there too.
#[derive(Debug, Clone)]
pub struct KeychainIdentity {
    /// The certificate, DER.
    certificate: Vec<u8>,
    /// The mail addresses the certificate names, lower-cased.
    emails: Vec<String>,
    /// Who issued it, in a word or two; may be empty.
    issuer: String,
    /// The end of its validity, as Unix seconds.
    not_after: i64,
    /// The private key, as the system's handle to it.
    #[cfg(target_os = "macos")]
    key: security_framework::key::SecKey,
}

impl KeychainIdentity {
    /// The mail addresses the certificate names, lower-cased.
    pub fn emails(&self) -> &[String] {
        &self.emails
    }

    /// Who issued the certificate: the issuer's organisation, or failing
    /// that its common name; empty when it has neither.
    pub fn issuer(&self) -> &str {
        &self.issuer
    }

    /// The end of the certificate's validity, as Unix seconds.
    pub fn not_after(&self) -> i64 {
        self.not_after
    }
}

impl SmimeIdentity for KeychainIdentity {
    fn certificate(&self) -> &[u8] {
        &self.certificate
    }

    #[cfg(target_os = "macos")]
    fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        use security_framework::key::Algorithm;
        let algorithm = match wrap {
            KeyWrap::Pkcs1 => Algorithm::RSAEncryptionPKCS1,
            KeyWrap::OaepSha1 => Algorithm::RSAEncryptionOAEPSHA1,
            KeyWrap::OaepSha256 => Algorithm::RSAEncryptionOAEPSHA256,
            KeyWrap::OaepSha384 => Algorithm::RSAEncryptionOAEPSHA384,
            KeyWrap::OaepSha512 => Algorithm::RSAEncryptionOAEPSHA512,
        };
        self.key.decrypt_data(algorithm, wrapped).ok().map(Zeroizing::new)
    }

    #[cfg(not(target_os = "macos"))]
    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }
}

#[cfg(target_os = "macos")]
pub use apple::keychain_identities;

#[cfg(not(target_os = "macos"))]
pub use unsupported::keychain_identities;

#[cfg(target_os = "macos")]
mod apple {
    use security_framework::identity::SecIdentity;
    use security_framework::item::{ItemClass, ItemSearchOptions, Limit, Reference, SearchResult};
    use security_framework::os::macos::keychain::SecKeychain;
    use x509_cert::der::Decode;
    use x509_cert::Certificate;

    use super::KeychainIdentity;
    use crate::certificate::issuer_name;

    /// The most identities read from the Keychain.
    const MAX_IDENTITIES: i64 = 64;

    /// Describe one identity.
    ///
    /// Input: the system's handle. Returns the identity, or `None` when
    /// its certificate cannot be read, names no mail address (a web
    /// server's, a VPN's), or its private key cannot be reached.
    fn describe(identity: &SecIdentity) -> Option<KeychainIdentity> {
        let certificate = identity.certificate().ok()?;
        let key = identity.private_key().ok()?;
        let der = certificate.to_der();
        let parsed = Certificate::from_der(&der).ok()?;
        let mut emails: Vec<String> = Vec::new();
        for email in certificate.email_addresses().unwrap_or_default() {
            let email = email.trim().to_lowercase();
            if !email.is_empty() && !emails.contains(&email) {
                emails.push(email);
            }
        }
        if emails.is_empty() {
            return None;
        }
        Some(KeychainIdentity {
            emails,
            issuer: issuer_name(&parsed),
            not_after: parsed.tbs_certificate().validity().not_after.to_unix_duration().as_secs() as i64,
            certificate: der,
            key,
        })
    }

    /// The mail identities in some keychains.
    ///
    /// Input: the keychains to look in; `None` for the ones the user's
    /// account searches. Returns the identities whose certificate names a
    /// mail address; empty when there are none or the search fails.
    pub(super) fn identities_in(keychains: Option<&[SecKeychain]>) -> Vec<KeychainIdentity> {
        let mut search = ItemSearchOptions::new();
        search.class(ItemClass::identity()).load_refs(true).limit(Limit::Max(MAX_IDENTITIES));
        if let Some(keychains) = keychains {
            search.keychains(keychains);
        }
        let Ok(found) = search.search() else { return Vec::new() };
        found
            .iter()
            .filter_map(|result| match result {
                SearchResult::Ref(Reference::Identity(identity)) => describe(identity),
                // The search asked for identity references only; anything
                // else is not one.
                _ => None,
            })
            .collect()
    }

    /// The user's mail identities: the certificates in their Keychain
    /// that name a mail address and have their private key there.
    ///
    /// Returns them in the Keychain's order; empty when there are none.
    /// Reading the list asks the user nothing; using a key may.
    pub fn keychain_identities() -> Vec<KeychainIdentity> {
        identities_in(None)
    }
}

#[cfg(not(target_os = "macos"))]
mod unsupported {
    use super::KeychainIdentity;

    /// The user's mail identities.
    ///
    /// Returns an empty list: this system has no S/MIME backend yet.
    pub fn keychain_identities() -> Vec<KeychainIdentity> {
        Vec::new()
    }
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use security_framework::os::macos::import_export::{ImportOptions, SecItems};
    use security_framework::os::macos::keychain::CreateOptions;

    use super::apple::identities_in;
    use crate::smime_decrypt::{decrypt_smime, SmimeDecryption};

    const READER_P12: &[u8] = include_bytes!("../tests/fixtures/smime-reader.p12");
    const READER_CERTIFICATE: &[u8] = include_bytes!("../tests/fixtures/smime-reader.der");
    const ENCRYPTED: &[u8] = include_bytes!("../tests/fixtures/smime-encrypted.eml");
    const ENCRYPTED_GCM: &[u8] = include_bytes!("../tests/fixtures/smime-encrypted-gcm.eml");

    /// The CMS object of a sample: its body, base64-decoded.
    fn cms(raw: &[u8]) -> Vec<u8> {
        use base64::Engine;
        let text = String::from_utf8_lossy(raw);
        let body = text.split_once("\r\n\r\n").or_else(|| text.split_once("\n\n")).unwrap().1;
        let compact: String = body.chars().filter(|c| !c.is_ascii_whitespace()).collect();
        base64::engine::general_purpose::STANDARD.decode(compact).unwrap()
    }

    /// The private key stays in a keychain and still opens mail. The
    /// keychain is a file of this test's own in a temporary directory: the
    /// user's keychains are neither read nor changed.
    #[test]
    fn an_identity_in_a_keychain_opens_mail() {
        let directory = std::env::temp_dir().join(format!("rimu-smime-test-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("test.keychain-db");
        let _ = std::fs::remove_file(&path);
        let keychain = CreateOptions::new().password("rimu-test").create(&path).unwrap();
        let mut items = SecItems::default();
        ImportOptions::new()
            .filename("reader.p12")
            .passphrase("rimu")
            .keychain(&keychain)
            .items(&mut items)
            .import(READER_P12)
            .unwrap();

        let identities = identities_in(Some(std::slice::from_ref(&keychain)));
        assert_eq!(identities.len(), 1);
        let reader = &identities[0];
        assert_eq!(reader.emails(), ["reader@rimu.example".to_string()]);
        assert_eq!(reader.issuer(), "Petrova Studio CA");
        assert!(reader.not_after() > 1_798_761_600, "valid past 2027");
        for sample in [ENCRYPTED, ENCRYPTED_GCM] {
            let SmimeDecryption::Opened(opened) = decrypt_smime(&cms(sample), &[reader]) else {
                panic!("did not open")
            };
            assert_eq!(opened.certificate, READER_CERTIFICATE);
            assert!(String::from_utf8_lossy(&opened.content).contains("The contract is ready to sign."));
        }
        drop(identities);
        drop(items);
        drop(keychain);
        std::fs::remove_dir_all(&directory).unwrap();
    }
}
