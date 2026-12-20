//! The user's S/MIME identities: certificates in the Keychain that have
//! their private key there too.
//!
//! Rimu never holds such a private key. The Keychain keeps it (or a smart
//! card does, which the Keychain shows the same way) and does the one
//! operation asked of it: unwrapping a message key, or signing a message
//! that is being sent. The first time, macOS
//! asks the user whether Rimu may use the key. Other systems have no
//! backend yet and list no identities.

use zeroize::Zeroizing;

use crate::smime_decrypt::{KeyWrap, SmimeIdentity};

/// The Keychain could not be searched for identities, so it is not known
/// which certificates the user has. Not the same as finding none.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeychainUnread;

/// What a search of the Keychain for mail identities found.
#[derive(Debug)]
pub struct KeychainSearch {
    /// The mail identities that could be read, in the Keychain's order.
    pub identities: Vec<KeychainIdentity>,
    /// Whether those are all the mail identities there are: false when
    /// an identity that may be for mail could not be read (its
    /// certificate, its addresses or its private key).
    pub complete: bool,
}

impl Default for KeychainSearch {
    /// Nothing found, and nothing left unread.
    fn default() -> Self {
        Self { identities: Vec::new(), complete: true }
    }
}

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
    /// The certificate and its key together, as the system's CMS encoder
    /// takes a signer.
    #[cfg(target_os = "macos")]
    identity: security_framework::identity::SecIdentity,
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

    /// As the trait says. The system's CMS encoder makes the object: it
    /// asks the Keychain for the one private-key operation, and adds the
    /// signing time, the ciphers this Mac reads (so that a reply can be
    /// encrypted) and the certificates between this one and its root that
    /// the Keychain holds, the root left out.
    #[cfg(target_os = "macos")]
    fn sign_detached(&self, content: &[u8]) -> Option<Vec<u8>> {
        use security_framework::cms::{CMSEncoder, SignedAttributes, CMS_DIGEST_ALGORITHM_SHA256};
        use security_framework_sys::cms::CMSCertificateChainMode;
        let encoder = CMSEncoder::create().ok()?;
        encoder.set_signer_algorithm(CMS_DIGEST_ALGORITHM_SHA256).ok()?;
        encoder.add_signers(std::slice::from_ref(&self.identity)).ok()?;
        encoder.set_has_detached_content(true).ok()?;
        encoder.add_signed_attributes(SignedAttributes::SIGNING_TIME | SignedAttributes::SMIME_CAPABILITIES).ok()?;
        encoder.set_certificate_chain_mode(CMSCertificateChainMode::kCMSCertificateChain).ok()?;
        encoder.update_content(content).ok()?;
        encoder.get_encoded_content().ok()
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

    use security_framework_sys::base::errSecItemNotFound;

    use super::{KeychainIdentity, KeychainSearch, KeychainUnread};
    use crate::certificate::{certificate_info, issuer_name};

    /// What one identity of a keychain turned out to be.
    enum Described {
        /// A mail identity that can be used.
        Mail(Box<KeychainIdentity>),
        /// Known not to be for mail: its certificate was read and names
        /// no mail address (a web server's, a VPN's).
        NotForMail,
        /// It may be for mail and could not be read: its certificate is
        /// unreadable, or it names a mail address and its private key
        /// cannot be reached.
        Unreadable,
    }

    /// The mail addresses of a certificate, when they can be determined.
    ///
    /// Inputs: what the system says the certificate's addresses are
    /// (`None` when it could not say) and the certificate, DER. The
    /// system's answer is used when there is one; otherwise the
    /// certificate is read here ([`certificate_info`]). Returns them
    /// lower-cased without repeats, empty for a certificate known to name
    /// none; `None` when neither source could tell.
    pub(super) fn mail_addresses(system: Option<Vec<String>>, der: &[u8]) -> Option<Vec<String>> {
        let listed = match system {
            Some(listed) => listed,
            None => certificate_info(der)?.emails,
        };
        let mut emails: Vec<String> = Vec::new();
        for email in listed {
            let email = email.trim().to_lowercase();
            if !email.is_empty() && !emails.contains(&email) {
                emails.push(email);
            }
        }
        Some(emails)
    }

    /// Describe one identity.
    ///
    /// Input: the system's handle. Returns what it is: a mail identity,
    /// one known not to be for mail, or one that may be for mail and
    /// could not be read. The last is not the same as the second: with
    /// one of those in the Keychain, the list of mail identities is not
    /// known to be complete.
    fn describe(identity: &SecIdentity) -> Described {
        let Ok(certificate) = identity.certificate() else { return Described::Unreadable };
        let der = certificate.to_der();
        let Ok(parsed) = Certificate::from_der(&der) else { return Described::Unreadable };
        let Some(emails) = mail_addresses(certificate.email_addresses().ok(), &der) else {
            return Described::Unreadable;
        };
        if emails.is_empty() {
            return Described::NotForMail;
        }
        let Ok(key) = identity.private_key() else { return Described::Unreadable };
        Described::Mail(Box::new(KeychainIdentity {
            emails,
            issuer: issuer_name(&parsed),
            not_after: parsed.tbs_certificate().validity().not_after.to_unix_duration().as_secs() as i64,
            certificate: der,
            key,
            identity: identity.clone(),
        }))
    }

    /// The mail identities in some keychains.
    ///
    /// Input: the keychains to look in; `None` for the ones the user's
    /// account searches. Every identity is looked at (a Keychain holds
    /// web, VPN and device identities too, so a count limit before the
    /// mail ones are picked out could hide a mail identity). Returns the
    /// identities whose certificate names a mail address (none when the
    /// keychains hold none) and whether that is all of them: not when an
    /// identity that may be for mail could not be read. Returns
    /// [`KeychainUnread`] when the search itself failed, which says
    /// nothing about what the keychains hold.
    pub(super) fn identities_in(keychains: Option<&[SecKeychain]>) -> Result<KeychainSearch, KeychainUnread> {
        let mut search = ItemSearchOptions::new();
        search.class(ItemClass::identity()).load_refs(true).limit(Limit::All);
        if let Some(keychains) = keychains {
            search.keychains(keychains);
        }
        let found = match search.search() {
            Ok(found) => found,
            Err(error) if error.code() == errSecItemNotFound => return Ok(KeychainSearch::default()),
            Err(_) => return Err(KeychainUnread),
        };
        let mut result = KeychainSearch::default();
        for item in &found {
            // The search asked for identity references only; anything
            // else is not one.
            let SearchResult::Ref(Reference::Identity(identity)) = item else { continue };
            match describe(identity) {
                Described::Mail(identity) => result.identities.push(*identity),
                Described::NotForMail => {}
                Described::Unreadable => result.complete = false,
            }
        }
        Ok(result)
    }

    /// The user's mail identities: the certificates in their Keychain
    /// that name a mail address and have their private key there.
    ///
    /// Returns them in the Keychain's order (none when there are none)
    /// with whether that is all of them, or [`KeychainUnread`] when the
    /// Keychain could not be searched. Reading the list asks the user
    /// nothing; using a key may.
    pub fn keychain_identities() -> Result<KeychainSearch, KeychainUnread> {
        identities_in(None)
    }
}

#[cfg(not(target_os = "macos"))]
mod unsupported {
    use super::{KeychainSearch, KeychainUnread};

    /// The user's mail identities.
    ///
    /// Returns [`KeychainUnread`]: this system has no S/MIME backend yet,
    /// so nothing can be said about the user's certificates.
    pub fn keychain_identities() -> Result<KeychainSearch, KeychainUnread> {
        Err(KeychainUnread)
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

    /// Run a check with the sample identity in a keychain of the test's
    /// own: a file in a temporary directory, removed afterwards. The
    /// user's keychains are neither read nor changed.
    ///
    /// Inputs: a name for the directory (unique per test) and the check,
    /// which is given the one identity found there.
    fn with_reader(name: &str, check: impl FnOnce(&super::KeychainIdentity)) {
        let directory = std::env::temp_dir().join(format!("rimu-smime-{name}-{}", std::process::id()));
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

        let found = identities_in(Some(std::slice::from_ref(&keychain))).unwrap();
        assert!(found.complete, "every identity in it was read");
        let identities = found.identities;
        assert_eq!(identities.len(), 1);
        check(&identities[0]);
        drop(identities);
        drop(items);
        drop(keychain);
        std::fs::remove_dir_all(&directory).unwrap();
    }

    /// An identity is "not for mail" only when its certificate is known
    /// to name no address; when nobody can tell, it is unreadable.
    #[test]
    fn addresses_that_cannot_be_determined_are_not_taken_for_none() {
        use super::apple::mail_addresses;
        let reader = include_bytes!("../tests/fixtures/smime-reader.der");
        let named = Some(vec!["reader@rimu.example".to_string()]);
        // The system's answer is used, tidied.
        let system = Some(vec![" Reader@Rimu.Example ".to_string(), "reader@rimu.example".to_string()]);
        assert_eq!(mail_addresses(system, reader), named);
        assert_eq!(mail_addresses(Some(Vec::new()), reader), Some(Vec::new()), "the system says it names none");
        // The system cannot say: the certificate is read here.
        assert_eq!(mail_addresses(None, reader), named);
        // Nobody can tell.
        assert_eq!(mail_addresses(None, b"not a certificate"), None);
    }

    /// A keychain that could be searched and holds nothing is "none", not
    /// a failed search.
    #[test]
    fn an_empty_keychain_has_no_identities_and_says_so() {
        let directory = std::env::temp_dir().join(format!("rimu-smime-empty-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("test.keychain-db");
        let _ = std::fs::remove_file(&path);
        let keychain = CreateOptions::new().password("rimu-test").create(&path).unwrap();
        let found = identities_in(Some(std::slice::from_ref(&keychain))).unwrap();
        assert!(found.identities.is_empty() && found.complete);
        drop(keychain);
        std::fs::remove_dir_all(&directory).unwrap();
    }

    /// The private key stays in a keychain and still opens mail.
    #[test]
    fn an_identity_in_a_keychain_opens_mail() {
        with_reader("open", |reader| {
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
        });
    }

    /// The private key stays in a keychain and signs outgoing mail: the
    /// check for incoming mail accepts the result, and no longer does
    /// when the content changed.
    #[test]
    fn an_identity_in_a_keychain_signs_mail() {
        use crate::smime::{verify_smime, SmimeOutcome};
        use crate::smime_decrypt::SmimeIdentity;
        const ROOT: &[u8] = include_bytes!("../tests/fixtures/smime-ca.der");
        let content = b"Content-Type: text/plain\r\n\r\nThe contract is ready to sign.\r\n";
        with_reader("sign", |reader| {
            let signed = reader.sign_detached(content).expect("a signature");
            match verify_smime(&signed, Some(content), &[ROOT.to_vec()]) {
                Some(SmimeOutcome::Valid(signer)) => {
                    assert_eq!(signer.emails, ["reader@rimu.example".to_string()]);
                }
                other => panic!("not valid: {other:?}"),
            }
            let changed = b"Content-Type: text/plain\r\n\r\nThe contract is ready to burn.\r\n";
            assert!(matches!(verify_smime(&signed, Some(changed), &[ROOT.to_vec()]), Some(SmimeOutcome::Invalid)));
            // SHA-256, not the encoder's old default.
            let sha256 = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01];
            assert!(signed.windows(sha256.len()).any(|window| window == sha256));
        });
    }
}
