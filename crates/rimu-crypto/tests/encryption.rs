//! Encrypting mail with throwaway keys made here, and opening it again:
//! with Rimu's own reader and, on request, with GnuPG.

use std::time::{SystemTime, UNIX_EPOCH};

use pgp::composed::{
    Deserializable, EncryptionCaps, Esk, KeyType, Message, SecretKeyParamsBuilder, SignedPublicKey, SubkeyParams,
    SubkeyParamsBuilder,
};
use pgp::ser::Serialize;
use pgp::types::KeyDetails;
use rimu_crypto::{
    decrypt_pgp, encrypt_pgp, PgpDecryption, PgpEncryptError, PgpKey, PgpOpened, PgpOutcome, PgpSecretKey,
};

/// What the tests encrypt.
const CONTENT: &[u8] = b"Content-Type: text/plain; charset=utf-8\r\n\r\nThe door code is 4471.\r\n";

/// A key that expired on 1 June 2020.
const EXPIRED: &[u8] = include_bytes!("fixtures/pgp-expired.key");
/// A key that signs and encrypts and expired on 1 June 2020.
const RAN_OUT: &[u8] = include_bytes!("fixtures/pgp-recipient-expired.key");
/// Anna's key, which only signs.
const SIGNS_ONLY: &[u8] = include_bytes!("fixtures/pgp-anna.key");

/// The current time in Unix seconds, never before a key just made.
fn now() -> u32 {
    u32::try_from(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()).unwrap()
}

/// A new key as Rimu makes one, for an address.
fn key(email: &str) -> PgpSecretKey {
    PgpSecretKey::generate("", email).unwrap()
}

/// Open an encrypted message with one key, knowing one sender's key.
fn open(armored: &str, reader: &PgpSecretKey, sender: &PgpKey) -> PgpDecryption {
    let lookup = |ids: &[String]| -> Vec<PgpKey> {
        [sender].into_iter().filter(|key| key.key_ids().iter().any(|id| ids.contains(id))).cloned().collect()
    };
    decrypt_pgp(armored.as_bytes(), std::slice::from_ref(reader), &lookup, u64::from(now()))
}

/// As [`open`], for a message that must open.
fn opened(armored: &str, reader: &PgpSecretKey, sender: &PgpKey) -> PgpOpened {
    match open(armored, reader, sender) {
        PgpDecryption::Opened(opened) => opened,
        other => panic!("did not open: {other:?}"),
    }
}

/// Subkey parameters: the algorithm and what the binding allows.
fn subkey(key_type: KeyType, sign: bool, encrypt: bool) -> SubkeyParams {
    SubkeyParamsBuilder::default()
        .key_type(key_type)
        .can_sign(sign)
        .can_encrypt(if encrypt { EncryptionCaps::All } else { EncryptionCaps::None })
        .build()
        .unwrap()
}

/// A key for `bo@studio.example` with an Ed25519 primary key that signs
/// and the given subkeys.
fn key_with(subkeys: Vec<SubkeyParams>) -> PgpSecretKey {
    let mut builder = SecretKeyParamsBuilder::default();
    builder.key_type(KeyType::Ed25519Legacy).can_certify(true).can_sign(true);
    builder.primary_user_id("Bo <bo@studio.example>".into());
    for params in subkeys {
        builder.subkey(params);
    }
    let key = builder.build().unwrap().generate(&mut rand::rng()).unwrap();
    PgpSecretKey::import(&key.to_bytes().unwrap(), None).unwrap()
}

#[test]
fn everyone_it_is_for_opens_it_and_sees_who_signed() {
    let (me, anna, tomas) = (key("me@work.example"), key("anna@petrova.example"), key("tomas@ruiz.example"));
    let recipients = [anna.public_key().clone(), me.public_key().clone()];
    let armored = encrypt_pgp(&me, CONTENT, &recipients, now()).unwrap();
    assert!(armored.starts_with("-----BEGIN PGP MESSAGE-----"), "{armored}");
    // Base64 has no spaces, so chance cannot write this.
    assert!(!armored.contains("door code is"));

    for reader in [&anna, &me] {
        let opened = opened(&armored, reader, me.public_key());
        assert_eq!(opened.content, CONTENT);
        let Some(PgpOutcome::Valid(signer)) = opened.signature else { panic!("{:?}", opened.signature) };
        assert_eq!(signer.emails, ["me@work.example".to_string()]);
    }
    assert_eq!(open(&armored, &tomas, me.public_key()), PgpDecryption::NoKey);
}

#[test]
fn a_changed_message_does_not_open() {
    let me = key("me@work.example");
    let armored = encrypt_pgp(&me, &CONTENT.repeat(20), &[me.public_key().clone()], now()).unwrap();
    // One character in the last full line of the base64: encrypted data.
    let mut changed = armored.into_bytes();
    let at = changed.len() - 200;
    changed[at] = if changed[at] == b'A' { b'B' } else { b'A' };
    assert_eq!(decrypt_pgp(&changed, &[me], &|_| Vec::new(), u64::from(now())), PgpDecryption::Damaged);
}

#[test]
fn the_subkey_made_for_encrypting_is_the_one_used() {
    let bo = key_with(vec![subkey(KeyType::Ed25519Legacy, true, false), subkey(KeyType::X25519, false, true)]);
    let me = key("me@work.example");
    let armored = encrypt_pgp(&me, CONTENT, &[bo.public_key().clone()], now()).unwrap();
    let certificate = SignedPublicKey::from_bytes(&bo.public_key().to_bytes()[..]).unwrap();
    let (message, _) = Message::from_string(&armored).unwrap();
    let Message::Encrypted { esk, .. } = &message else { panic!("not encrypted") };
    let [Esk::PublicKeyEncryptedSessionKey(packet)] = &esk[..] else { panic!("{} recipients", esk.len()) };
    assert_eq!(*packet.id().unwrap(), certificate.public_subkeys[1].key.legacy_key_id());
    assert_eq!(opened(&armored, &bo, me.public_key()).content, CONTENT);
}

#[test]
fn a_key_that_cannot_be_encrypted_to_stops_the_message() {
    let me = key("me@work.example");
    let signs_only = key_with(vec![subkey(KeyType::Ed25519Legacy, true, false)]);
    let unusable = [
        PgpKey::from_bytes(EXPIRED).unwrap(),
        PgpKey::from_bytes(SIGNS_ONLY).unwrap(),
        signs_only.public_key().clone(),
    ];
    for theirs in unusable {
        assert!(!theirs.can_encrypt_at(now()));
        let recipients = [me.public_key().clone(), theirs.clone()];
        assert_eq!(
            encrypt_pgp(&me, CONTENT, &recipients, now()),
            Err(PgpEncryptError::KeyNotUsable { fingerprint: theirs.fingerprint() })
        );
    }
    assert!(me.public_key().can_encrypt_at(now()));
    assert!(!me.public_key().can_encrypt_at(1_000_000_000), "before the key was made");
}

#[test]
fn a_key_that_ran_out_is_told_from_one_that_never_encrypted() {
    let expired = PgpKey::from_bytes_unnamed(RAN_OUT).unwrap();
    assert!(!expired.can_encrypt_at(now()) && expired.encryption_expired_at(now()));
    assert!(!expired.encryption_expired_at(1_580_000_000), "it was good in January 2020");
    for never in [SIGNS_ONLY, EXPIRED] {
        assert!(!PgpKey::from_bytes_unnamed(never).unwrap().encryption_expired_at(now()));
    }
    assert!(!key("anna@petrova.example").public_key().encryption_expired_at(now()));
}

#[test]
fn nothing_is_encrypted_for_nobody_or_without_a_signature() {
    let me = key("me@work.example");
    assert_eq!(encrypt_pgp(&me, CONTENT, &[], now()), Err(PgpEncryptError::Failed));

    // A key whose primary key only certifies and whose subkey only decrypts.
    let mut builder = SecretKeyParamsBuilder::default();
    builder.key_type(KeyType::Ed25519Legacy).can_certify(true).can_sign(false);
    builder.primary_user_id("<bo@studio.example>".into()).subkey(subkey(KeyType::X25519, false, true));
    let bytes = builder.build().unwrap().generate(&mut rand::rng()).unwrap().to_bytes().unwrap();
    let decrypts_only = PgpSecretKey::import(&bytes, None).unwrap();
    assert_eq!(
        encrypt_pgp(&decrypts_only, CONTENT, &[me.public_key().clone()], now()),
        Err(PgpEncryptError::NoSigningKey)
    );
}

#[test]
fn a_key_sent_with_mail_names_one_address_and_still_does_its_work() {
    let mut builder = SecretKeyParamsBuilder::default();
    builder.key_type(KeyType::Ed25519Legacy).can_certify(true).can_sign(true);
    builder.primary_user_id("Bo <bo@studio.example>".into()).user_ids(vec!["Bo <bo@home.example>".into()]);
    builder.subkey(subkey(KeyType::X25519, false, true));
    let bytes = builder.build().unwrap().generate(&mut rand::rng()).unwrap().to_bytes().unwrap();
    let bo = PgpSecretKey::import(&bytes, None).unwrap();
    assert_eq!(bo.public_key().emails().len(), 2);

    let sent = bo.public_key().minimal_for("bo@home.example", now()).unwrap();
    let sent = PgpKey::from_bytes(&sent).unwrap();
    assert_eq!(sent.emails(), ["bo@home.example".to_string()]);
    assert_eq!(sent.fingerprint(), bo.public_key().fingerprint());

    let me = key("me@work.example");
    let to_bo = encrypt_pgp(&me, CONTENT, std::slice::from_ref(&sent), now()).unwrap();
    assert_eq!(opened(&to_bo, &bo, me.public_key()).content, CONTENT);
    let from_bo = encrypt_pgp(&bo, CONTENT, &[me.public_key().clone()], now()).unwrap();
    assert!(matches!(opened(&from_bo, &me, &sent).signature, Some(PgpOutcome::Valid(_))));

    assert_eq!(bo.public_key().minimal_for("someone@else.example", now()), None);
    assert_eq!(PgpKey::from_bytes(SIGNS_ONLY).unwrap().minimal_for("anna@petrova.example", now()), None);
}

/// The number of packets in a key's binary form.
///
/// Input: the key. Walks the packet headers (RFC 9580, section 4.2), so it
/// does not depend on a reader of keys.
fn packets(key: &[u8]) -> usize {
    let (mut at, mut count) = (0, 0);
    while let Some(&tag) = key.get(at) {
        let next = |offset: usize| usize::from(key[at + offset]);
        let (header, length) = if tag & 0x40 != 0 {
            match next(1) {
                length @ 0..=191 => (2, length),
                first @ 192..=223 => (3, ((first - 192) << 8) + next(2) + 192),
                255 => (6, (next(2) << 24) | (next(3) << 16) | (next(4) << 8) | next(5)),
                partial => panic!("partial length {partial}"),
            }
        } else {
            match tag & 3 {
                0 => (2, next(1)),
                1 => (3, (next(1) << 8) | next(2)),
                2 => (5, (next(1) << 24) | (next(2) << 16) | (next(3) << 8) | next(4)),
                _ => panic!("no length"),
            }
        };
        at += header + length;
        count += 1;
    }
    assert_eq!(at, key.len());
    count
}

#[test]
fn a_key_sent_with_mail_is_five_packets_or_is_not_sent() {
    let encrypts = || subkey(KeyType::X25519, false, true);
    let signs = || subkey(KeyType::Ed25519Legacy, true, false);
    for (name, subkeys) in [("plain", vec![encrypts()]), ("signs apart", vec![signs(), encrypts()])] {
        let bo = key_with(subkeys);
        let sent = bo.public_key().minimal_for("bo@studio.example", now()).unwrap();
        assert_eq!(packets(&sent), 5, "{name}");
        let read = PgpKey::from_bytes(&sent).unwrap();
        assert_eq!(read.fingerprint(), bo.public_key().fingerprint(), "{name}");
        let to_bo = encrypt_pgp(&key("me@work.example"), CONTENT, &[read], now()).unwrap();
        assert!(matches!(open(&to_bo, &bo, bo.public_key()), PgpDecryption::Opened(_)), "{name}");
    }

    // The primary key only certifies: the five packets have no place for the subkey that signs.
    let mut builder = SecretKeyParamsBuilder::default();
    builder.key_type(KeyType::Ed25519Legacy).can_certify(true).can_sign(false);
    builder.primary_user_id("<bo@studio.example>".into()).subkey(signs()).subkey(encrypts());
    let bytes = builder.build().unwrap().generate(&mut rand::rng()).unwrap().to_bytes().unwrap();
    let certifies = PgpSecretKey::import(&bytes, None).unwrap();
    assert!(certifies.public_key().can_encrypt_at(now()));
    assert_eq!(certifies.public_key().minimal_for("bo@studio.example", now()), None);
}

/// GnuPG opens what Rimu encrypts and accepts the signature inside. Run
/// with `cargo test -p rimu-crypto --test encryption -- --ignored`.
#[test]
#[ignore = "needs GnuPG on the PATH"]
fn gnupg_opens_it_and_accepts_the_signature() {
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;

    let home = std::env::temp_dir().join(format!("rimu-gpg-{}", std::process::id()));
    std::fs::create_dir(&home).unwrap();
    std::fs::set_permissions(&home, std::fs::Permissions::from_mode(0o700)).unwrap();
    let gpg = |arguments: &[&str]| {
        let output = Command::new("gpg").env("GNUPGHOME", &home).args(["--batch", "--yes"]).args(arguments).output();
        let output = output.unwrap();
        (output.status.success(), output.stdout, String::from_utf8_lossy(&output.stderr).into_owned())
    };
    let (me, anna) = (key("me@work.example"), key("anna@petrova.example"));
    let path = |name: &str| home.join(name).to_str().unwrap().to_string();
    std::fs::write(path("anna.key"), &*anna.to_bytes()).unwrap();
    std::fs::write(path("me.key"), me.public_key().minimal_for("me@work.example", now()).unwrap()).unwrap();
    let recipients = [anna.public_key().clone(), me.public_key().clone()];
    std::fs::write(path("mail.asc"), encrypt_pgp(&me, CONTENT, &recipients, now()).unwrap()).unwrap();

    let imported = gpg(&["--import", &path("anna.key"), &path("me.key")]);
    let decrypted = gpg(&["--status-fd", "2", "--decrypt", &path("mail.asc")]);
    let _ = Command::new("gpgconf").env("GNUPGHOME", &home).args(["--kill", "all"]).status();
    std::fs::remove_dir_all(&home).unwrap();
    assert!(imported.0, "{}", imported.2);
    assert!(decrypted.0, "{}", decrypted.2);
    assert_eq!(decrypted.1, CONTENT);
    assert!(decrypted.2.contains("GOODSIG"), "{}", decrypted.2);
}
