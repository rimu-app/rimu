//! Opening the encrypted sample messages in `tests/fixtures` (made by
//! `make.sh` there) with the reader's test keys, which are kept in that
//! directory for this purpose and protect nothing.

use pgp::composed::{Deserializable, MessageBuilder, SignedPublicKey};
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use rimu_crypto::{decrypt_pgp, PgpDecryption, PgpKey, PgpOutcome, PgpSecretKey, PgpUnchecked};
use rimu_mime::{encrypted_message, EncryptedMessage};

const READER: &[u8] = include_bytes!("fixtures/pgp-reader.secret.key");
const READER_PUBLIC: &[u8] = include_bytes!("fixtures/pgp-reader.key");
const LOCKED: &[u8] = include_bytes!("fixtures/pgp-locked.secret.asc");
const ANNA_KEY: &[u8] = include_bytes!("fixtures/pgp-anna.key");
const BILLING_KEY: &[u8] = include_bytes!("fixtures/pgp-billing.key");
const ENCRYPTED: &[u8] = include_bytes!("fixtures/pgp-encrypted.eml");
const UNSIGNED: &[u8] = include_bytes!("fixtures/pgp-encrypted-unsigned.eml");
const MIME_SIGNED: &[u8] = include_bytes!("fixtures/pgp-encrypted-mime-signed.eml");
const FOR_LOCKED: &[u8] = include_bytes!("fixtures/pgp-encrypted-locked.eml");
const FOR_OTHER: &[u8] = include_bytes!("fixtures/pgp-encrypted-other.eml");

/// A time after every sample was made: 1 January 2027.
const NOW: u64 = 1_798_761_600;

/// The encrypted part of a PGP/MIME sample.
fn data(raw: &[u8]) -> Vec<u8> {
    match encrypted_message(raw) {
        Some(EncryptedMessage::Pgp { data }) => data,
        other => panic!("not PGP/MIME: {other:?}"),
    }
}

/// The reader's key without a passphrase.
fn reader() -> PgpSecretKey {
    PgpSecretKey::import(READER, None).unwrap()
}

/// Open a sample with some keys, knowing some senders' keys.
fn open(raw: &[u8], keys: &[PgpSecretKey], senders: &[&[u8]]) -> PgpDecryption {
    let senders: Vec<PgpKey> = senders.iter().map(|bytes| PgpKey::from_bytes(bytes).unwrap()).collect();
    let lookup = |ids: &[String]| -> Vec<PgpKey> {
        senders.iter().filter(|key| key.key_ids().iter().any(|id| ids.contains(id))).cloned().collect()
    };
    decrypt_pgp(&data(raw), keys, &lookup, NOW)
}

#[test]
fn a_message_opens_with_the_readers_key() {
    let PgpDecryption::Opened(opened) = open(UNSIGNED, &[reader()], &[]) else { panic!("did not open") };
    let text = String::from_utf8(opened.content).unwrap();
    assert!(text.starts_with("Content-Type: text/plain"), "{text}");
    assert!(text.contains("The door code is 4471."), "{text}");
    assert_eq!(opened.key_id, reader().public_key().key_id());
    assert_eq!(opened.signature, None);
}

#[test]
fn the_signature_inside_is_checked_with_the_senders_key() {
    let PgpDecryption::Opened(opened) = open(ENCRYPTED, &[reader()], &[ANNA_KEY]) else { panic!("did not open") };
    assert!(String::from_utf8_lossy(&opened.content).contains("The offer is 4,200 euros."));
    let Some(PgpOutcome::Valid(signer)) = opened.signature else { panic!("{:?}", opened.signature) };
    assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    // Without her key, or with somebody else's, nothing is checked.
    for senders in [&[][..], &[BILLING_KEY][..]] {
        let PgpDecryption::Opened(opened) = open(ENCRYPTED, &[reader()], senders) else { panic!("did not open") };
        assert_eq!(opened.signature, Some(PgpOutcome::NotChecked(PgpUnchecked::NoKey)));
    }
}

#[test]
fn a_signed_part_inside_comes_out_as_it_is() {
    let PgpDecryption::Opened(opened) = open(MIME_SIGNED, &[reader()], &[ANNA_KEY]) else { panic!("did not open") };
    assert_eq!(opened.signature, None, "the signature is a MIME part, not an OpenPGP packet");
    assert!(String::from_utf8_lossy(&opened.content).starts_with("Content-Type: multipart/signed"));
}

#[test]
fn the_right_key_is_found_among_several() {
    let locked = PgpSecretKey::import(LOCKED, Some("correct horse")).unwrap();
    let keys = [reader(), locked.clone()];
    let PgpDecryption::Opened(opened) = open(FOR_LOCKED, &keys, &[]) else { panic!("did not open") };
    assert_eq!(opened.key_id, locked.public_key().key_id());
    let PgpDecryption::Opened(opened) = open(UNSIGNED, &keys, &[]) else { panic!("did not open") };
    assert_eq!(opened.key_id, reader().public_key().key_id());
}

#[test]
fn a_message_for_somebody_else_has_no_key() {
    assert_eq!(open(FOR_OTHER, &[reader()], &[]), PgpDecryption::NoKey);
    assert_eq!(open(FOR_LOCKED, &[reader()], &[]), PgpDecryption::NoKey);
    assert_eq!(open(UNSIGNED, &[], &[]), PgpDecryption::NoKey);
}

/// Change one character in the middle of an armored message's base64.
fn tampered(armored: &[u8]) -> Vec<u8> {
    let mut bytes = armored.to_vec();
    let lines: Vec<usize> = bytes.iter().enumerate().filter(|(_, byte)| **byte == b'\n').map(|(at, _)| at).collect();
    let at = lines[lines.len() / 2] + 10;
    bytes[at] = if bytes[at] == b'A' { b'B' } else { b'A' };
    bytes
}

#[test]
fn a_changed_message_gives_nothing() {
    // GnuPG's OCB packet.
    let changed = tampered(&data(UNSIGNED));
    assert_eq!(decrypt_pgp(&changed, &[reader()], &|_| Vec::new(), NOW), PgpDecryption::Damaged);
}

#[test]
fn the_standard_packet_opens_and_a_changed_one_gives_nothing() {
    // The standard format (SEIPD version 1), made here with rPGP because
    // GnuPG writes OCB to the keys it made.
    let public = SignedPublicKey::from_bytes(READER_PUBLIC).unwrap();
    let subkey = &public.public_subkeys[0];
    let text = b"Content-Type: text/plain\r\n\r\nMeet at nine.\r\n".repeat(200);
    let mut builder =
        MessageBuilder::from_bytes("", text.clone()).seipd_v1(rand::thread_rng(), SymmetricKeyAlgorithm::AES256);
    builder.encrypt_to_key(rand::thread_rng(), subkey).unwrap();
    let encrypted = builder.to_vec(rand::thread_rng()).unwrap();

    let PgpDecryption::Opened(opened) = decrypt_pgp(&encrypted, &[reader()], &|_| Vec::new(), NOW) else {
        panic!("did not open")
    };
    assert_eq!(opened.content, text);

    // Flip one bit in the encrypted data, well past the packet headers:
    // the modification detection code no longer fits, and not one byte of
    // the text comes out.
    let mut changed = encrypted.clone();
    let at = changed.len() / 2;
    changed[at] ^= 0x01;
    assert_eq!(decrypt_pgp(&changed, &[reader()], &|_| Vec::new(), NOW), PgpDecryption::Damaged);
    // Cut short.
    assert_eq!(
        decrypt_pgp(&encrypted[..encrypted.len() - 30], &[reader()], &|_| Vec::new(), NOW),
        PgpDecryption::Damaged
    );
}

#[test]
fn bytes_that_are_not_an_encrypted_message_give_nothing() {
    let keys = [reader()];
    assert_eq!(decrypt_pgp(b"", &keys, &|_| Vec::new(), NOW), PgpDecryption::Damaged);
    assert_eq!(decrypt_pgp(b"hello", &keys, &|_| Vec::new(), NOW), PgpDecryption::Damaged);
    assert_eq!(decrypt_pgp(READER_PUBLIC, &keys, &|_| Vec::new(), NOW), PgpDecryption::Damaged);
}

mod smime {
    //! S/MIME: the samples are opened with the reader's test certificate,
    //! with the `rsa` crate standing in for the Keychain's private key.

    use rimu_crypto::{decrypt_smime, is_smime_encrypted, KeyWrap, SmimeDecryption, SmimeIdentity};
    use rimu_mime::{encrypted_message, EncryptedMessage};
    use rsa::pkcs8::DecodePrivateKey;
    use rsa::{Oaep, Pkcs1v15Encrypt, RsaPrivateKey};
    use zeroize::Zeroizing;

    const READER_CERTIFICATE: &[u8] = include_bytes!("fixtures/smime-reader.der");
    const READER_KEY: &[u8] = include_bytes!("fixtures/smime-reader.key.der");
    const CA: &[u8] = include_bytes!("fixtures/smime-ca.der");
    const CBC: &[u8] = include_bytes!("fixtures/smime-encrypted.eml");
    const TRIPLE_DES: &[u8] = include_bytes!("fixtures/smime-encrypted-3des.eml");
    const GCM: &[u8] = include_bytes!("fixtures/smime-encrypted-gcm.eml");
    const STREAM: &[u8] = include_bytes!("fixtures/smime-encrypted-stream.eml");
    const FOR_OTHER: &[u8] = include_bytes!("fixtures/smime-encrypted-other.eml");
    const SIGNED_OPAQUE: &[u8] = include_bytes!("fixtures/smime-opaque.eml");

    /// A certificate with a private key held in memory.
    struct TestIdentity {
        certificate: Vec<u8>,
        key: RsaPrivateKey,
    }

    impl SmimeIdentity for TestIdentity {
        fn certificate(&self) -> &[u8] {
            &self.certificate
        }

        fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
            let key = match wrap {
                KeyWrap::Pkcs1 => self.key.decrypt(Pkcs1v15Encrypt, wrapped),
                KeyWrap::OaepSha1 => self.key.decrypt(Oaep::new::<sha1::Sha1>(), wrapped),
                KeyWrap::OaepSha256 => self.key.decrypt(Oaep::new::<sha2::Sha256>(), wrapped),
                KeyWrap::OaepSha384 => self.key.decrypt(Oaep::new::<sha2::Sha384>(), wrapped),
                KeyWrap::OaepSha512 => self.key.decrypt(Oaep::new::<sha2::Sha512>(), wrapped),
            };
            key.ok().map(Zeroizing::new)
        }
    }

    /// The reader's identity.
    fn reader() -> TestIdentity {
        TestIdentity {
            certificate: READER_CERTIFICATE.to_vec(),
            key: RsaPrivateKey::from_pkcs8_der(READER_KEY).unwrap(),
        }
    }

    /// The CMS object of an S/MIME sample.
    fn cms(raw: &[u8]) -> Vec<u8> {
        match encrypted_message(raw) {
            Some(EncryptedMessage::Smime { cms, .. }) => cms,
            other => panic!("not S/MIME: {other:?}"),
        }
    }

    /// Open a sample with the reader's identity.
    fn open(raw: &[u8]) -> SmimeDecryption {
        decrypt_smime(&cms(raw), &[&reader()])
    }

    #[test]
    fn every_kind_of_sample_opens() {
        for (name, sample) in [("cbc", CBC), ("3des", TRIPLE_DES), ("gcm", GCM), ("stream", STREAM)] {
            assert!(is_smime_encrypted(&cms(sample)), "{name}");
            let SmimeDecryption::Opened(opened) = open(sample) else { panic!("{name} did not open") };
            let text = String::from_utf8(opened.content).unwrap();
            // What is inside is a signed part of Anna's.
            assert!(text.contains("Content-Type: multipart/signed"), "{name}: {text}");
            assert!(text.contains("The contract is ready to sign."), "{name}: {text}");
            assert_eq!(opened.certificate, READER_CERTIFICATE, "{name}");
        }
    }

    #[test]
    fn mail_for_somebody_else_has_no_key() {
        assert_eq!(open(FOR_OTHER), SmimeDecryption::NoKey);
        assert_eq!(decrypt_smime(&cms(CBC), &[]), SmimeDecryption::NoKey);
        // The right key under the wrong certificate is not asked.
        let wrong = TestIdentity { certificate: CA.to_vec(), key: reader().key };
        assert_eq!(decrypt_smime(&cms(CBC), &[&wrong]), SmimeDecryption::NoKey);
    }

    #[test]
    fn signed_data_is_not_encrypted() {
        let Some(EncryptedMessage::Smime { .. }) = encrypted_message(SIGNED_OPAQUE) else {
            // The signed sample says what it is, so it is not handed out.
            let body = SIGNED_OPAQUE.split(|byte| *byte == b'\n').skip_while(|line| line.len() > 1).skip(1);
            let base64: Vec<u8> =
                body.flat_map(|line| line.iter().copied().filter(|byte| !byte.is_ascii_whitespace())).collect();
            use base64::Engine;
            let der = base64::engine::general_purpose::STANDARD.decode(base64).unwrap();
            assert!(!is_smime_encrypted(&der));
            assert_eq!(decrypt_smime(&der, &[&reader()]), SmimeDecryption::NotEncrypted);
            return;
        };
        panic!("signed data was handed out as encrypted");
    }

    #[test]
    fn a_changed_message_with_gcm_gives_nothing() {
        let mut changed = cms(GCM);
        let at = changed.len() - 200;
        changed[at] ^= 0x01;
        assert_eq!(decrypt_smime(&changed, &[&reader()]), SmimeDecryption::Damaged);
        // The tag itself.
        let mut changed = cms(GCM);
        let at = changed.len() - 1;
        changed[at] ^= 0x01;
        assert_eq!(decrypt_smime(&changed, &[&reader()]), SmimeDecryption::Damaged);
    }

    #[test]
    fn a_key_that_does_not_unwrap_or_bytes_that_are_not_cms_give_nothing() {
        // The reader's certificate with another private key: the message is
        // for it and does not open.
        let other = TestIdentity {
            certificate: READER_CERTIFICATE.to_vec(),
            key: RsaPrivateKey::new(&mut rand::thread_rng(), 2048).unwrap(),
        };
        assert_eq!(decrypt_smime(&cms(GCM), &[&other]), SmimeDecryption::Damaged);
        assert_eq!(decrypt_smime(b"", &[&reader()]), SmimeDecryption::Damaged);
        assert_eq!(decrypt_smime(b"hello", &[&reader()]), SmimeDecryption::Damaged);
        let whole = cms(CBC);
        assert_eq!(decrypt_smime(&whole[..whole.len() / 2], &[&reader()]), SmimeDecryption::Damaged);
        assert!(!is_smime_encrypted(b"hello"));
    }
}
