//! Signature checks on the sample messages in `tests/fixtures` (made by
//! `make.sh` there with throwaway keys and a throwaway certificate
//! authority).

use rimu_crypto::{autocrypt_key, pgp_signature_issuers, verify_pgp, verify_pgp_at, PgpKey, PgpOutcome, PgpUnchecked};
use rimu_mime::{autocrypt_headers, signed_message, SignatureKind, SignedMessage};

#[cfg(target_os = "macos")]
mod support;

const ANNA_KEY: &[u8] = include_bytes!("fixtures/pgp-anna.key");
const BILLING_KEY: &[u8] = include_bytes!("fixtures/pgp-billing.key");
const EXPIRED_KEY: &[u8] = include_bytes!("fixtures/pgp-expired.key");
const PGP_SIGNED: &[u8] = include_bytes!("fixtures/pgp-signed.eml");
const PGP_AUTOCRYPT: &[u8] = include_bytes!("fixtures/pgp-autocrypt.eml");
const PGP_OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/pgp-other-address.eml");
const PGP_EXPIRED_KEY: &[u8] = include_bytes!("fixtures/pgp-expired-key.eml");
const PGP_EXPIRED_SIGNATURE: &[u8] = include_bytes!("fixtures/pgp-expired-signature.eml");
const PGP_SHA1: &[u8] = include_bytes!("fixtures/pgp-sha1.eml");
const IVAN_KEY: &[u8] = include_bytes!("fixtures/pgp-ivan.key");
const IVAN_SECOND_SUBKEY: &[u8] = include_bytes!("fixtures/pgp-ivan-second-subkey.key");
const IVAN_REVOKED: &[u8] = include_bytes!("fixtures/pgp-ivan-revoked.key");
const PGP_IVAN: &[u8] = include_bytes!("fixtures/pgp-ivan.eml");
const PGP_IVAN_SECOND_SUBKEY: &[u8] = include_bytes!("fixtures/pgp-ivan-second-subkey.eml");
const OLGA_KEY: &[u8] = include_bytes!("fixtures/pgp-olga.key");
const OLGA_LIMITED: &[u8] = include_bytes!("fixtures/pgp-olga-limited.key");
const PGP_OLGA: &[u8] = include_bytes!("fixtures/pgp-olga.eml");
const PGP_OLGA_LATE: &[u8] = include_bytes!("fixtures/pgp-olga-late.eml");
const FOREIGN_REVOCATION: &[u8] = include_bytes!("fixtures/pgp-foreign-revocation.sig");
const NINA_KEY: &[u8] = include_bytes!("fixtures/pgp-nina.key");
const NINA_RENEWED: &[u8] = include_bytes!("fixtures/pgp-nina-renewed.key");
const PGP_NINA: &[u8] = include_bytes!("fixtures/pgp-nina.eml");
const PAUL_KEY: &[u8] = include_bytes!("fixtures/pgp-paul.key");
const PAUL_GRANTED: &[u8] = include_bytes!("fixtures/pgp-paul-granted.key");
const PGP_PAUL_EARLY: &[u8] = include_bytes!("fixtures/pgp-paul-early.eml");
const PGP_PAUL_LATE: &[u8] = include_bytes!("fixtures/pgp-paul-late.eml");
const VERA_KEY: &[u8] = include_bytes!("fixtures/pgp-vera.key");
const PGP_VERA_EARLY: &[u8] = include_bytes!("fixtures/pgp-vera-early.eml");
const RITA_KEY: &[u8] = include_bytes!("fixtures/pgp-rita.key");
const RITA_REVOKED: &[u8] = include_bytes!("fixtures/pgp-rita-revoked.key");
const PGP_RITA: &[u8] = include_bytes!("fixtures/pgp-rita.eml");
const SHA1_CERTIFIED_KEY: &[u8] = include_bytes!("fixtures/pgp-sha1-certified.key");

/// Take a PGP/MIME message apart.
///
/// Input: the raw message. Returns the signed bytes and the signature.
fn pgp_parts(raw: &[u8]) -> (Vec<u8>, Vec<u8>) {
    match signed_message(raw) {
        Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) => (content, signature),
        other => panic!("not a PGP/MIME message: {other:?}"),
    }
}

/// Read a sample key.
fn key(bytes: &[u8]) -> PgpKey {
    PgpKey::from_bytes(bytes).expect("a sample key")
}

/// Replace text in a raw message.
///
/// Inputs: the message, the text to find (present exactly once) and its
/// replacement. Returns the changed message.
fn replaced(raw: &[u8], from: &str, to: &str) -> Vec<u8> {
    let text = String::from_utf8(raw.to_vec()).unwrap();
    assert_eq!(text.matches(from).count(), 1, "{from:?}");
    text.replace(from, to).into_bytes()
}

#[test]
fn a_pgp_signature_holds_with_the_signers_key() {
    let (content, signature) = pgp_parts(PGP_SIGNED);
    let anna = key(ANNA_KEY);
    let PgpOutcome::Valid(signer) = verify_pgp(&content, &signature, &[key(BILLING_KEY), anna.clone()]) else {
        panic!("not valid");
    };
    assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    assert_eq!(signer.key_id, anna.key_id());
    assert_eq!(signer.fingerprint, anna.fingerprint());
    assert!(anna.key_ids().contains(&pgp_signature_issuers(&signature)[0]));
}

#[test]
fn a_changed_message_does_not_pass() {
    let changed = replaced(PGP_SIGNED, "next mail", "next mall");
    let (content, signature) = pgp_parts(&changed);
    assert_eq!(verify_pgp(&content, &signature, &[key(ANNA_KEY)]), PgpOutcome::Invalid);
}

#[test]
fn changes_outside_the_signed_part_do_not_matter() {
    let changed = replaced(PGP_SIGNED, "Subject: Signed with PGP", "Subject: Fwd: [list] Signed with PGP");
    let (content, signature) = pgp_parts(&changed);
    assert!(matches!(verify_pgp(&content, &signature, &[key(ANNA_KEY)]), PgpOutcome::Valid(_)));
}

#[test]
fn without_the_signers_key_nothing_is_checked() {
    let (content, signature) = pgp_parts(PGP_SIGNED);
    assert_eq!(verify_pgp(&content, &signature, &[]), PgpOutcome::NotChecked(PgpUnchecked::NoKey));
    assert_eq!(verify_pgp(&content, &signature, &[key(BILLING_KEY)]), PgpOutcome::NotChecked(PgpUnchecked::NoKey));
    assert_eq!(
        verify_pgp(&content, b"not a signature", &[key(ANNA_KEY)]),
        PgpOutcome::NotChecked(PgpUnchecked::Unreadable)
    );
    assert_eq!(verify_pgp(&content, b"", &[key(ANNA_KEY)]), PgpOutcome::NotChecked(PgpUnchecked::Unreadable));
    assert!(pgp_signature_issuers(b"not a signature").is_empty());
}

#[test]
fn the_signer_is_reported_whoever_the_message_claims_to_be_from() {
    // Signed by billing@, sent as anna@: the check names the key's own address.
    let (content, signature) = pgp_parts(PGP_OTHER_ADDRESS);
    let PgpOutcome::Valid(signer) = verify_pgp(&content, &signature, &[key(ANNA_KEY), key(BILLING_KEY)]) else {
        panic!("not valid");
    };
    assert_eq!(signer.emails, ["billing@petrova.example".to_string()]);
}

#[test]
fn a_signature_made_while_the_key_was_good_still_holds() {
    // The key expired in June 2020; the message was signed in March 2020.
    let (content, signature) = pgp_parts(PGP_EXPIRED_KEY);
    assert!(matches!(verify_pgp(&content, &signature, &[key(EXPIRED_KEY)]), PgpOutcome::Valid(_)));
}

/// Whether a sample message's signature holds with some keys.
///
/// Inputs: the raw message and the keys. Returns the outcome.
fn checked(raw: &[u8], keys: &[PgpKey]) -> PgpOutcome {
    let (content, signature) = pgp_parts(raw);
    verify_pgp(&content, &signature, keys)
}

#[test]
fn a_signature_made_with_sha1_is_passed_over() {
    assert_eq!(checked(PGP_SHA1, &[key(BILLING_KEY)]), PgpOutcome::NotChecked(PgpUnchecked::WeakHash));
    // The same key's ordinary signature holds.
    assert!(matches!(checked(PGP_OTHER_ADDRESS, &[key(BILLING_KEY)]), PgpOutcome::Valid(_)));
    // A changed message under a SHA-1 signature is not called "changed"
    // either: the signature says nothing.
    let changed = replaced(PGP_SHA1, "next mail", "next mall");
    assert_eq!(checked(&changed, &[key(BILLING_KEY)]), PgpOutcome::NotChecked(PgpUnchecked::WeakHash));
}

#[test]
fn a_signature_that_has_run_out_is_passed_over() {
    // Made on 1 March 2020 to last one day.
    let (content, signature) = pgp_parts(PGP_EXPIRED_SIGNATURE);
    let keys = [key(EXPIRED_KEY)];
    let made = 1_583_020_800;
    assert!(matches!(verify_pgp_at(&content, &signature, &keys, made + 3_600), PgpOutcome::Valid(_)));
    assert_eq!(
        verify_pgp_at(&content, &signature, &keys, made + 86_400),
        PgpOutcome::NotChecked(PgpUnchecked::Expired)
    );
    assert_eq!(verify_pgp(&content, &signature, &keys), PgpOutcome::NotChecked(PgpUnchecked::Expired));
}

#[test]
fn a_signature_dated_ahead_of_the_clock_is_passed_over() {
    let (content, signature) = pgp_parts(PGP_OLGA_LATE);
    let keys = [key(OLGA_KEY)];
    // Dated 1 June 2025.
    let made = 1_748_736_000;
    assert_eq!(
        verify_pgp_at(&content, &signature, &keys, made - 2 * 86_400),
        PgpOutcome::NotChecked(PgpUnchecked::FutureDate)
    );
    assert!(matches!(verify_pgp_at(&content, &signature, &keys, made - 3_600), PgpOutcome::Valid(_)));
}

#[test]
fn a_revoked_subkey_signs_nothing_and_an_older_copy_of_the_key_does_not_undo_it() {
    let (first, revoked) = (key(IVAN_KEY), key(IVAN_REVOKED));
    assert!(matches!(checked(PGP_IVAN, std::slice::from_ref(&first)), PgpOutcome::Valid(_)));
    assert_eq!(checked(PGP_IVAN, std::slice::from_ref(&revoked)), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // Learned in either order, the revocation stays.
    assert_eq!(checked(PGP_IVAN, &[first.merged_with(&revoked)]), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    assert_eq!(checked(PGP_IVAN, &[revoked.merged_with(&first)]), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // The subkey that was not revoked still signs.
    assert!(matches!(checked(PGP_IVAN_SECOND_SUBKEY, &[revoked]), PgpOutcome::Valid(_)));
}

#[test]
fn a_newer_copy_of_a_key_brings_its_new_subkey() {
    let (first, second) = (key(IVAN_KEY), key(IVAN_SECOND_SUBKEY));
    assert_eq!(
        checked(PGP_IVAN_SECOND_SUBKEY, std::slice::from_ref(&first)),
        PgpOutcome::NotChecked(PgpUnchecked::NoKey)
    );
    let merged = first.merged_with(&second);
    assert!(matches!(checked(PGP_IVAN_SECOND_SUBKEY, std::slice::from_ref(&merged)), PgpOutcome::Valid(_)));
    assert!(matches!(checked(PGP_IVAN, std::slice::from_ref(&merged)), PgpOutcome::Valid(_)));
    assert_eq!(merged.key_ids().len(), 3);
    assert_eq!(merged.fingerprint(), first.fingerprint());
    // Merging what is already there changes nothing, and neither does
    // another person's key.
    assert_eq!(merged.merged_with(&second).to_bytes(), merged.to_bytes());
    assert_eq!(first.merged_with(&key(ANNA_KEY)).to_bytes(), first.to_bytes());
}

#[test]
fn what_a_subkey_may_do_is_read_as_of_the_signature() {
    // The subkey could sign from January 2024 and was limited to signing
    // in to servers in January 2025.
    let (early, limited) = (key(OLGA_KEY), key(OLGA_LIMITED));
    let both = early.merged_with(&limited);
    assert!(
        matches!(checked(PGP_OLGA, std::slice::from_ref(&both)), PgpOutcome::Valid(_)),
        "June 2024, while it could sign"
    );
    assert_eq!(
        checked(PGP_OLGA_LATE, &[both]),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood),
        "June 2025, after the limit"
    );
    // A copy that only has the newer state cannot say what the subkey
    // was allowed before it.
    assert_eq!(checked(PGP_OLGA, &[limited]), PgpOutcome::NotChecked(PgpUnchecked::NoKeyHistory));
    assert!(matches!(checked(PGP_OLGA_LATE, &[early]), PgpOutcome::Valid(_)));
}

#[test]
fn a_subkey_past_its_end_signs_nothing_until_a_copy_brings_the_renewal() {
    // The subkey ran out on 1 June 2024; the message claims September 2024.
    let (old, renewed) = (key(NINA_KEY), key(NINA_RENEWED));
    assert_eq!(checked(PGP_NINA, std::slice::from_ref(&old)), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // Renewed in May 2024 until 2026: the newer copy brings the later end.
    assert!(matches!(checked(PGP_NINA, std::slice::from_ref(&renewed)), PgpOutcome::Valid(_)));
    assert!(matches!(checked(PGP_NINA, &[old.merged_with(&renewed)]), PgpOutcome::Valid(_)));
    assert!(matches!(checked(PGP_NINA, &[renewed.merged_with(&old)]), PgpOutcome::Valid(_)));
}

#[test]
fn a_later_leave_to_sign_does_not_reach_back() {
    // The subkey was for signing in to servers from January 2024 and was
    // allowed to sign in January 2025.
    let (before, granted) = (key(PAUL_KEY), key(PAUL_GRANTED));
    let both = before.merged_with(&granted);
    assert_eq!(
        checked(PGP_PAUL_EARLY, std::slice::from_ref(&both)),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood),
        "June 2024, before the leave"
    );
    assert!(matches!(checked(PGP_PAUL_LATE, &[both]), PgpOutcome::Valid(_)), "June 2025");
    assert_eq!(
        checked(PGP_PAUL_LATE, &[before]),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood),
        "a copy that never heard of the leave"
    );
    // The later copy alone, as a reader who first met the key in 2025
    // has it: it does not vouch for June 2024 either.
    assert_eq!(
        checked(PGP_PAUL_EARLY, std::slice::from_ref(&granted)),
        PgpOutcome::NotChecked(PgpUnchecked::NoKeyHistory),
        "June 2024, with the later copy alone"
    );
    assert!(matches!(checked(PGP_PAUL_LATE, &[granted]), PgpOutcome::Valid(_)));
}

#[test]
fn an_address_added_to_a_key_later_did_not_sign_earlier_mail() {
    // The key named vera@petrova.example from January 2024 and
    // vera@lind.example from January 2025; the message claims June 2024.
    let vera = key(VERA_KEY);
    assert_eq!(vera.emails(), ["vera@petrova.example".to_string(), "vera@lind.example".to_string()]);
    let PgpOutcome::Valid(signer) = checked(PGP_VERA_EARLY, &[vera]) else { panic!("not valid") };
    assert_eq!(signer.emails, ["vera@petrova.example".to_string()]);
}

#[test]
fn a_copy_that_revokes_the_only_address_ends_what_the_key_signs() {
    let rita = key(RITA_KEY);
    let PgpOutcome::Valid(signer) = checked(PGP_RITA, std::slice::from_ref(&rita)) else { panic!("not valid") };
    assert_eq!(signer.emails, ["rita@berg.example".to_string()]);
    // A copy with that address revoked names nobody: not a key to learn...
    assert!(PgpKey::from_bytes(RITA_REVOKED).is_none());
    // ...and still news of a key already known.
    let news = PgpKey::from_bytes_unnamed(RITA_REVOKED).expect("a key");
    assert!(news.emails().is_empty());
    let merged = rita.merged_with(&news);
    assert!(merged.emails().is_empty());
    assert_eq!(checked(PGP_RITA, std::slice::from_ref(&merged)), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // The older copy does not bring the address back.
    assert_eq!(checked(PGP_RITA, &[merged.merged_with(&rita)]), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    let stored = PgpKey::from_bytes_unnamed(&merged.to_bytes()).expect("a key");
    assert_eq!(checked(PGP_RITA, &[stored]), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
}

#[test]
fn a_key_whose_own_signatures_use_sha1_names_nobody() {
    // Certified with SHA-1 in 2024, after SHA-1 stopped counting.
    assert!(PgpKey::from_bytes(SHA1_CERTIFIED_KEY).is_none());
    let key = PgpKey::from_bytes_unnamed(SHA1_CERTIFIED_KEY).expect("a key");
    assert!(key.emails().is_empty());
}

#[test]
fn a_revocation_somebody_else_made_does_not_end_a_key() {
    // Another key's revocation, put where Anna's own would be: right after
    // her primary key packet (a two-byte header and the length it gives).
    assert_eq!(ANNA_KEY[0], 0x98);
    let end = 2 + usize::from(ANNA_KEY[1]);
    let forged = [&ANNA_KEY[..end], FOREIGN_REVOCATION, &ANNA_KEY[end..]].concat();
    let forged = key(&forged);
    assert!(matches!(checked(PGP_SIGNED, std::slice::from_ref(&forged)), PgpOutcome::Valid(_)));
    // Merging does not even keep it.
    let anna = key(ANNA_KEY);
    assert_eq!(anna.merged_with(&forged).to_bytes(), anna.to_bytes());
}

#[test]
fn the_key_in_an_autocrypt_header_checks_the_message_it_came_with() {
    let headers = autocrypt_headers(PGP_AUTOCRYPT);
    let found = autocrypt_key(&headers, "Anna@Petrova.example").expect("an Autocrypt key");
    assert_eq!(found.addr, "anna@petrova.example");
    assert_eq!(found.key.fingerprint(), key(ANNA_KEY).fingerprint());
    let (content, signature) = pgp_parts(PGP_AUTOCRYPT);
    assert!(matches!(verify_pgp(&content, &signature, &[found.key]), PgpOutcome::Valid(_)));
}

#[test]
fn an_autocrypt_header_counts_only_when_it_is_the_senders_and_well_formed() {
    let headers = autocrypt_headers(PGP_AUTOCRYPT);
    let value = headers[0].clone();
    assert!(autocrypt_key(&headers, "billing@petrova.example").is_none(), "for another address");
    assert!(autocrypt_key(&[], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&[value.clone(), value.clone()], "anna@petrova.example").is_none(), "two headers");
    let critical = format!("urgent=1; {value}");
    assert!(autocrypt_key(&[critical], "anna@petrova.example").is_none(), "an unknown attribute");
    let ignorable = format!("_note=1; {value}");
    assert!(autocrypt_key(&[ignorable], "anna@petrova.example").is_some());
    let cut = value[..value.len() - 40].to_string();
    assert!(autocrypt_key(&[cut], "anna@petrova.example").is_none(), "a damaged key");
    assert!(autocrypt_key(&["addr=anna@petrova.example".to_string()], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&["keydata=AAAA".to_string()], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&["nonsense".to_string()], "anna@petrova.example").is_none());
}

#[cfg(target_os = "macos")]
mod smime {
    use rimu_crypto::{smime_content, verify_smime, SmimeOutcome};
    use rimu_mime::{signed_message, SignatureKind, SignedMessage};

    use super::replaced;
    use super::support::watch_port;

    const ROOT: &[u8] = include_bytes!("fixtures/smime-ca.der");
    const SIGNED: &[u8] = include_bytes!("fixtures/smime-signed.eml");
    const OPAQUE: &[u8] = include_bytes!("fixtures/smime-opaque.eml");
    const OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/smime-other-address.eml");
    const EXPIRED: &[u8] = include_bytes!("fixtures/smime-expired.eml");
    const WEB_CERTIFICATE: &[u8] = include_bytes!("fixtures/smime-web-certificate.eml");
    const ENCRYPT_ONLY: &[u8] = include_bytes!("fixtures/smime-encrypt-only.eml");
    const NO_KEY_USAGE: &[u8] = include_bytes!("fixtures/smime-no-key-usage.eml");
    const NON_REPUDIATION: &[u8] = include_bytes!("fixtures/smime-non-repudiation.eml");
    const MISSING_INTERMEDIATE: &[u8] = include_bytes!("fixtures/smime-missing-intermediate.eml");
    const INTERMEDIATE: &[u8] = include_bytes!("fixtures/smime-intermediate.der");

    /// Check a sample S/MIME message.
    ///
    /// Inputs: the raw message and whether the samples' own root counts as
    /// trusted. Returns the outcome.
    fn check(raw: &[u8], trust_root: bool) -> Option<SmimeOutcome> {
        let roots = if trust_root { vec![ROOT.to_vec()] } else { Vec::new() };
        match signed_message(raw)? {
            SignedMessage::Detached { kind: SignatureKind::Smime, content, signature } => {
                verify_smime(&signature, Some(&content), &roots)
            }
            SignedMessage::Detached { kind: SignatureKind::Pgp, .. } => panic!("a PGP message"),
            SignedMessage::Opaque { cms } => verify_smime(&cms, None, &roots),
        }
    }

    #[test]
    fn a_signature_holds_under_a_trusted_root() {
        let Some(SmimeOutcome::Valid(signer)) = check(SIGNED, true) else {
            panic!("not valid: {:?}", check(SIGNED, true));
        };
        assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
        assert_eq!(signer.issuer, "Petrova Studio CA");
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
        assert!(signer.not_after > now + 2000 * 86_400, "{}", signer.not_after);
        assert!(!signer.certificate.is_empty());
    }

    #[test]
    fn a_root_this_mac_does_not_know_is_not_trusted() {
        let Some(SmimeOutcome::Untrusted(signer)) = check(SIGNED, false) else {
            panic!("not untrusted: {:?}", check(SIGNED, false));
        };
        assert_eq!(signer.issuer, "Petrova Studio CA");
        assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    }

    #[test]
    fn a_changed_message_does_not_pass() {
        let changed = replaced(SIGNED, "ready to sign", "ready to burn");
        assert_eq!(check(&changed, true), Some(SmimeOutcome::Invalid));
    }

    #[test]
    fn an_opaque_signed_message_gives_its_content_and_holds() {
        let Some(SignedMessage::Opaque { cms }) = signed_message(OPAQUE) else { panic!("not opaque") };
        let content = smime_content(&cms).expect("content");
        assert_eq!(content, b"Content-Type: text/plain\r\n\r\nThe contract is ready to sign.\r\nAnna\r\n");
        assert!(matches!(check(OPAQUE, true), Some(SmimeOutcome::Valid(_))));
    }

    #[test]
    fn the_signer_is_reported_whoever_the_message_claims_to_be_from() {
        let Some(SmimeOutcome::Valid(signer)) = check(OTHER_ADDRESS, true) else { panic!("not valid") };
        assert_eq!(signer.emails, ["billing@petrova.example".to_string()]);
    }

    #[test]
    fn an_expired_certificate_is_reported_with_its_end_date() {
        let Some(SmimeOutcome::Expired(signer)) = check(EXPIRED, true) else {
            panic!("not expired: {:?}", check(EXPIRED, true));
        };
        // 1 Jan 2021 00:00:00 UTC.
        assert_eq!(signer.not_after, 1_609_459_200);
    }

    #[test]
    fn a_web_server_certificate_does_not_sign_mail() {
        assert!(matches!(check(WEB_CERTIFICATE, true), Some(SmimeOutcome::Untrusted(_))));
    }

    #[test]
    fn a_certificate_that_may_only_encrypt_does_not_sign_mail() {
        // Mail protection is allowed, signing is not: key usage says
        // keyEncipherment alone (RFC 8550, section 4.4.2).
        let Some(SmimeOutcome::Untrusted(signer)) = check(ENCRYPT_ONLY, true) else {
            panic!("{:?}", check(ENCRYPT_ONLY, true));
        };
        assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    }

    #[test]
    fn a_certificate_without_key_usage_or_for_non_repudiation_signs_mail() {
        // No key usage means no limit; nonRepudiation alone is enough
        // (RFC 8550, section 4.4.2).
        for sample in [NO_KEY_USAGE, NON_REPUDIATION] {
            assert!(matches!(check(sample, true), Some(SmimeOutcome::Valid(_))), "{:?}", check(sample, true));
        }
    }

    #[test]
    fn a_missing_issuer_is_not_fetched() {
        // The certificate names 127.0.0.1:47613 as the place to fetch its
        // issuer, which the message does not carry. Listen there: nobody
        // may come. Without the listener nothing would be observed, so a
        // port that is taken fails the test.
        let issuer_address = watch_port(47613).unwrap_or_else(|error| panic!("{error}"));
        let Some(SmimeOutcome::Untrusted(signer)) = check(MISSING_INTERMEDIATE, true) else {
            panic!("{:?}", check(MISSING_INTERMEDIATE, true));
        };
        assert_eq!(signer.issuer, "Petrova Studio CA");
        // A fetch would be made by the system's trust service a moment later.
        std::thread::sleep(std::time::Duration::from_millis(1500));
        assert_eq!(issuer_address.nobody_came(), Ok(()), "something fetched the issuer");
        // With the issuer at hand the same signature holds, so only the
        // missing certificate stood in the way.
        let Some(SignedMessage::Detached { content, signature, .. }) = signed_message(MISSING_INTERMEDIATE) else {
            panic!("not detached")
        };
        let roots = [ROOT.to_vec(), INTERMEDIATE.to_vec()];
        assert!(matches!(verify_smime(&signature, Some(&content), &roots), Some(SmimeOutcome::Valid(_))));
    }

    #[test]
    fn a_signature_without_its_content_is_not_checked_and_does_not_crash() {
        // The signature part of a detached message, handed over as if the
        // content were inside it.
        let Some(SignedMessage::Detached { signature, .. }) = signed_message(SIGNED) else { panic!() };
        assert_eq!(verify_smime(&signature, None, &[ROOT.to_vec()]), None);
        assert_eq!(rimu_crypto::smime_content(&signature), None);
    }

    #[test]
    fn bytes_that_are_not_cms_give_none() {
        assert_eq!(verify_smime(b"", None, &[]), None);
        assert_eq!(verify_smime(b"not cms", Some(b"content"), &[]), None);
        assert_eq!(smime_content(b"not cms"), None);
        assert_eq!(smime_content(b""), None);
        // A detached signature has no content inside.
        let Some(SignedMessage::Detached { signature, .. }) = signed_message(SIGNED) else { panic!("not detached") };
        assert_eq!(smime_content(&signature), None);
    }
}
