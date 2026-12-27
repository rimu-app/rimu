//! OpenPGP keys with a history: what a key was allowed to do when a
//! message was signed, which is not always what it is allowed now.
//!
//! The keys here are made by the test itself, with rPGP, so that every
//! signature on them can carry the date, the hash and the lifetime the
//! case needs. Nothing is read from a keyring and nothing is stored.

mod forge;

use forge::{days, mid, year, Forge};
use pgp::composed::KeyType;
use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::Signature;
use pgp::types::SignedUser;
use rimu_crypto::{verify_pgp, PgpKey, PgpOutcome, PgpUnchecked};

/// A key that signs with Ed25519, the kind most keys made today are.
fn forge() -> Forge {
    Forge::new(KeyType::Ed25519Legacy)
}

const TEXT: &[u8] = b"Content-Type: text/plain\r\n\r\nThe invoice is attached.\r\n";
const SHA256: HashAlgorithm = HashAlgorithm::Sha256;

/// Check a signature over [`TEXT`] against one copy of a key.
fn checked(signature: &[u8], key: &[u8]) -> PgpOutcome {
    let key = PgpKey::from_bytes_unnamed(key).expect("a key");
    verify_pgp(TEXT, signature, &[key])
}

/// The addresses a valid outcome names; panics for any other outcome.
fn signed_by(outcome: PgpOutcome) -> Vec<String> {
    match outcome {
        PgpOutcome::Valid(signer) => signer.emails,
        PgpOutcome::Invalid | PgpOutcome::NotChecked(_) => panic!("not valid: {outcome:?}"),
    }
}

#[test]
fn a_forged_key_signs_when_nothing_is_wrong_with_it() {
    // The plain case, so that the cases below fail for their own reason.
    let forge = forge();
    let key = forge.public(
        vec![forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None)],
        vec![forge.binding(year(2020), None)],
    );
    assert_eq!(signed_by(checked(&forge.signature(false, TEXT, mid(2024)), &key)), ["zoe@forge.example"]);
    assert_eq!(signed_by(checked(&forge.signature(true, TEXT, mid(2024)), &key)), ["zoe@forge.example"]);
    let other = forge.signature(true, b"another text", mid(2024));
    assert_eq!(checked(&other, &key), PgpOutcome::Invalid);
}

#[test]
fn a_sha1_self_signature_counts_for_nothing_whatever_date_it_claims() {
    // The certification says 2019, before SHA-1 was given up. A forger
    // writes any date, so the date does not bring the hash back.
    let forge = Forge::new(KeyType::Rsa(2048));
    let key = forge.public(
        vec![forge.user("Old <old@forge.example>", HashAlgorithm::Sha1, year(2019) + 86_400 * 400, None)],
        vec![forge.binding(year(2021), None)],
    );
    assert!(PgpKey::from_bytes(&key).is_none(), "a key first seen today names nobody");
    let modern = forge.signature(false, TEXT, mid(2025));
    assert_eq!(checked(&modern, &key), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    assert_eq!(
        checked(&forge.signature(true, TEXT, mid(2025)), &key),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood)
    );

    // The same key signed again with SHA-256 names its owner.
    let renewed = forge.public(vec![forge.user("Old <old@forge.example>", SHA256, year(2024), None)], vec![]);
    assert_eq!(signed_by(checked(&modern, &renewed)), ["old@forge.example"]);
}

#[test]
fn a_copy_with_only_a_later_leave_to_sign_does_not_vouch_for_earlier_mail() {
    // The binding is from 2025. Whether the subkey was allowed to sign in
    // 2024 this copy cannot say.
    let forge = forge();
    let user = forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None);
    let later = forge.public(vec![user.clone()], vec![forge.binding(year(2025), None)]);
    let early = forge.signature(true, TEXT, mid(2024));
    assert_eq!(checked(&early, &later), PgpOutcome::NotChecked(PgpUnchecked::NoKeyHistory));
    assert_eq!(signed_by(checked(&forge.signature(true, TEXT, mid(2025)), &later)), ["zoe@forge.example"]);

    // A copy that still has the binding of the time settles it.
    let whole = forge.public(vec![user], vec![forge.binding(year(2020), None), forge.binding(year(2025), None)]);
    assert_eq!(signed_by(checked(&early, &whole)), ["zoe@forge.example"]);
}

#[test]
fn a_copy_with_only_a_later_user_id_does_not_vouch_for_earlier_mail() {
    let forge = forge();
    let later = forge.public(vec![forge.user("Zoe <zoe@forge.example>", SHA256, year(2025), None)], vec![]);
    let early = forge.signature(false, TEXT, mid(2024));
    assert_eq!(checked(&early, &later), PgpOutcome::NotChecked(PgpUnchecked::NoKeyHistory));
    assert_eq!(signed_by(checked(&forge.signature(false, TEXT, mid(2025)), &later)), ["zoe@forge.example"]);
}

#[test]
fn a_binding_that_ran_out_before_the_signature_signs_nothing() {
    // The key and the subkey never expire; the binding itself was good
    // for a year from January 2023.
    let forge = forge();
    let key = forge.public(
        vec![forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None)],
        vec![forge.binding(year(2023), Some(days(365)))],
    );
    assert_eq!(signed_by(checked(&forge.signature(true, TEXT, mid(2023)), &key)), ["zoe@forge.example"]);
    assert_eq!(
        checked(&forge.signature(true, TEXT, mid(2025)), &key),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood)
    );
    // The primary key is not held back by its subkey's binding.
    assert_eq!(signed_by(checked(&forge.signature(false, TEXT, mid(2025)), &key)), ["zoe@forge.example"]);
}

#[test]
fn a_user_id_signature_that_ran_out_no_longer_names_the_address() {
    let forge = forge();
    let short = forge.user("Zoe <zoe@forge.example>", SHA256, year(2023), Some(days(365)));
    let lasting = forge.user("Zoe <zoe@work.example>", SHA256, year(2023), None);

    // With another user id still in force the key signs, for that one.
    let both = forge.public(vec![short.clone(), lasting], vec![]);
    let mut in_time = signed_by(checked(&forge.signature(false, TEXT, mid(2023)), &both));
    in_time.sort();
    assert_eq!(in_time, ["zoe@forge.example", "zoe@work.example"]);
    assert_eq!(signed_by(checked(&forge.signature(false, TEXT, mid(2025)), &both)), ["zoe@work.example"]);

    // With nothing else in force the key has no standing at all.
    let alone = forge.public(vec![short], vec![]);
    assert_eq!(signed_by(checked(&forge.signature(false, TEXT, mid(2023)), &alone)), ["zoe@forge.example"]);
    assert_eq!(
        checked(&forge.signature(false, TEXT, mid(2025)), &alone),
        PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood)
    );
}

/// A megabyte, the most a key may weigh.
const MEGABYTE: usize = 1024 * 1024;

/// A user id whose text is padded so that the whole key reaches a size.
///
/// Inputs: the forge, the other user ids and subkey signatures of the
/// key, and the size the key should have. Returns the padding user id.
fn padding(forge: &Forge, users: &[SignedUser], on_subkey: &[Signature], size: usize) -> SignedUser {
    let pad =
        |length: usize| forge.user(&format!("{} <pad@forge.example>", "p".repeat(length)), SHA256, year(2020), None);
    let with = |user: SignedUser| {
        let mut all = users.to_vec();
        all.push(user);
        forge.public(all, on_subkey.to_vec()).len()
    };
    let overhead = with(pad(100_000)) - 100_000;
    let user = pad(size - overhead);
    // A signature's two numbers are a byte shorter now and then.
    assert!(with(user.clone()).abs_diff(size) <= 4, "the padded key has the size asked for");
    user
}

#[test]
fn a_revocation_is_kept_when_the_key_is_already_as_large_as_a_key_may_be() {
    let forge = forge();
    let zoe = forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None);
    let binding = forge.binding(year(2020), None);
    let pad = padding(&forge, std::slice::from_ref(&zoe), std::slice::from_ref(&binding), MEGABYTE - 40);
    let full = forge.public(vec![zoe.clone(), pad.clone()], vec![binding.clone()]);
    let message = forge.signature(true, TEXT, mid(2024));
    assert!(matches!(checked(&message, &full), PgpOutcome::Valid(_)));

    // The owner's next copy says the subkey was stolen. With it the key
    // is over a megabyte.
    let revoked =
        forge.public(vec![zoe.clone(), pad.clone()], vec![binding.clone(), forge.subkey_revocation(year(2026))]);
    assert!(revoked.len() > MEGABYTE);
    let stored = PgpKey::from_bytes_unnamed(&full).expect("the stored key");
    let news = PgpKey::from_bytes_unnamed(&revoked).expect("the copy with the revocation");
    let merged = stored.merged_with(&news);
    assert!(merged.to_bytes().len() > full.len(), "the revocation was taken");
    assert_eq!(checked(&message, &merged.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // And an older copy does not undo it.
    let again = PgpKey::from_bytes_unnamed(&merged.to_bytes()).expect("the merged key reads back").merged_with(&stored);
    assert_eq!(checked(&message, &again.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));

    // A copy that takes the key past the room it has is taken whole all
    // the same. The key can then no longer be read, so it signs nothing,
    // and an older copy does not bring it back.
    let big = forge.user(&format!("{} <big@forge.example>", "b".repeat(70_000)), SHA256, year(2026), None);
    let more = forge.public(vec![zoe, big], vec![binding]);
    let merged = stored.merged_with(&PgpKey::from_bytes_unnamed(&more).expect("the larger copy"));
    assert!(PgpKey::from_bytes_unnamed(&merged.to_bytes()).is_none(), "too large to be believed");
}

/// A key just under a megabyte whose subkey may sign, the pieces it is
/// made of, and a message its subkey signed in 2024.
struct Full {
    forge: Forge,
    zoe: SignedUser,
    pad: SignedUser,
    binding: Signature,
    stored: PgpKey,
    message: Vec<u8>,
}

/// Make a [`Full`] key.
///
/// Input: whether the stored copy has the subkey at all. Returns the
/// key, 40 bytes under a megabyte either way.
fn full(with_subkey: bool) -> Full {
    let forge = forge();
    let zoe = forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None);
    let binding = forge.binding(year(2020), None);
    let on_subkey = if with_subkey { vec![binding.clone()] } else { Vec::new() };
    let pad = padding(&forge, std::slice::from_ref(&zoe), &on_subkey, MEGABYTE - 40);
    let stored =
        PgpKey::from_bytes_unnamed(&forge.public(vec![zoe.clone(), pad.clone()], on_subkey)).expect("the stored key");
    let message = forge.signature(true, TEXT, mid(2026));
    Full { forge, zoe, pad, binding, stored, message }
}

/// Write a key out and read it back, as the store does between launches.
fn reopened(key: &PgpKey) -> PgpKey {
    PgpKey::from_bytes_unnamed(&key.to_bytes()).expect("the stored key reads back")
}

#[test]
fn a_binding_that_takes_signing_away_is_kept_when_the_key_is_as_large_as_a_key_may_be() {
    let Full { forge, zoe, pad, binding, stored, message } = full(true);
    assert!(matches!(checked(&message, &stored.to_bytes()), PgpOutcome::Valid(_)));

    // In 2025 the owner binds the subkey again, without leave to sign.
    let limited = forge.public(vec![zoe, pad], vec![binding, forge.binding_without_signing(year(2025))]);
    assert!(limited.len() > MEGABYTE);
    let merged = reopened(&stored.merged_with(&PgpKey::from_bytes_unnamed(&limited).expect("the newer copy")));
    assert_eq!(checked(&message, &merged.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // The older copy fits, and does not bring the leave back.
    let again = reopened(&merged.merged_with(&stored));
    assert_eq!(checked(&message, &again.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
    // Mail from before the change is still the subkey's.
    assert!(matches!(checked(&forge.signature(true, TEXT, mid(2024)), &again.to_bytes()), PgpOutcome::Valid(_)));
}

#[test]
fn a_subkey_first_seen_with_its_revocation_stays_revoked_when_an_older_copy_brings_it() {
    let Full { forge, zoe, pad, binding, stored, message } = full(false);
    assert_eq!(checked(&message, &stored.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::NoKey));

    // The first copy that shows the subkey also says it was stolen, and
    // is over a megabyte.
    let revoked = forge.public(vec![zoe.clone(), pad], vec![binding.clone(), forge.subkey_revocation(year(2025))]);
    assert!(revoked.len() > MEGABYTE);
    let merged = reopened(&stored.merged_with(&PgpKey::from_bytes_unnamed(&revoked).expect("the newer copy")));
    // An older, small copy has the subkey without the revocation.
    let small = forge.public(vec![zoe], vec![binding]);
    let again = reopened(&merged.merged_with(&PgpKey::from_bytes_unnamed(&small).expect("the older copy")));
    assert_eq!(checked(&message, &again.to_bytes()), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood));
}

#[test]
fn a_user_id_first_seen_with_its_revocation_stays_revoked_when_an_older_copy_brings_it() {
    let Full { forge, zoe, pad, binding, stored, .. } = full(true);
    let new = forge.user("Zoe <zoe@new.example>", SHA256, year(2021), None);
    let mut revoked_user = new.clone();
    revoked_user.signatures.push(forge.user_revocation("Zoe <zoe@new.example>", year(2025)));
    let revoked = forge.public(vec![zoe.clone(), pad, revoked_user], vec![binding.clone()]);
    assert!(revoked.len() > MEGABYTE);
    let merged = reopened(&stored.merged_with(&PgpKey::from_bytes_unnamed(&revoked).expect("the newer copy")));
    let small = forge.public(vec![zoe, new], vec![binding]);
    let again = reopened(&merged.merged_with(&PgpKey::from_bytes_unnamed(&small).expect("the older copy")));
    let message = forge.signature(false, TEXT, mid(2026));
    assert_eq!(signed_by(checked(&message, &again.to_bytes())), ["zoe@forge.example", "pad@forge.example"]);
}

#[test]
fn a_back_signature_counts_only_while_it_is_itself_in_force() {
    // The binding and both keys are good throughout. The subkey's own
    // word that it belongs to the key was given in 2022 for a year.
    let forge = forge();
    let key = forge.public(
        vec![forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None)],
        vec![forge.binding_backed(year(2020), year(2022), Some(days(365)))],
    );
    let at = |made: u32| checked(&forge.signature(true, TEXT, made), &key);
    assert!(matches!(at(mid(2022)), PgpOutcome::Valid(_)));
    assert_eq!(at(mid(2021)), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood), "before it was given");
    assert_eq!(at(year(2022) + 365 * 86_400), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood), "at its end");
    assert_eq!(at(mid(2024)), PgpOutcome::NotChecked(PgpUnchecked::KeyNotGood), "after its end");
    // The primary key's own signatures do not depend on it.
    assert!(matches!(checked(&forge.signature(false, TEXT, mid(2024)), &key), PgpOutcome::Valid(_)));
}

/// What three messages of the subkey get from a key: one signed in 2023,
/// one in the middle of 2024 and one in 2026.
///
/// Inputs: the key's maker and the key as stored. Returns whether each
/// has a valid mark, in that order; all false for a key that cannot be
/// read back.
fn marks(forge: &Forge, key: &PgpKey) -> [bool; 3] {
    let Some(key) = PgpKey::from_bytes_unnamed(&key.to_bytes()) else { return [false; 3] };
    [mid(2023), mid(2024), mid(2026)].map(|made| {
        matches!(verify_pgp(TEXT, &forge.signature(true, TEXT, made), std::slice::from_ref(&key)), PgpOutcome::Valid(_))
    })
}

#[test]
fn leave_to_sign_taken_away_for_a_while_is_remembered_whatever_the_size_and_the_order() {
    // Leave given in 2020, taken away at the start of 2024 and given
    // back at the start of 2025.
    for with_padding in [false, true] {
        let forge = forge();
        let zoe = forge.user("Zoe <zoe@forge.example>", SHA256, year(2020), None);
        let granted = forge.binding(year(2020), None);
        let withdrawn = forge.binding_without_signing(year(2024));
        let restored = forge.binding(year(2025), None);
        let mut users = vec![zoe.clone()];
        if with_padding {
            users.push(padding(&forge, std::slice::from_ref(&zoe), std::slice::from_ref(&granted), MEGABYTE - 40));
        }
        let copy = |on_subkey: Vec<Signature>| {
            PgpKey::from_bytes_unnamed(&forge.public(users.clone(), on_subkey)).expect("a copy of the key")
        };
        let stored = copy(vec![granted.clone()]);
        assert_eq!(marks(&forge, &stored), [true, true, true]);

        // Both later bindings in one copy.
        let both = copy(vec![granted.clone(), withdrawn.clone(), restored.clone()]);
        assert_eq!(both.to_bytes().len() > MEGABYTE, with_padding);
        let merged = reopened(&stored.merged_with(&both));
        assert_eq!(marks(&forge, &merged), [true, false, true], "padding: {with_padding}");
        assert_eq!(marks(&forge, &reopened(&merged.merged_with(&stored))), [true, false, true]);

        // The giving back first, the taking away after it.
        let later = reopened(&stored.merged_with(&copy(vec![granted.clone(), restored.clone()])));
        assert_eq!(marks(&forge, &later), [true, true, true]);
        let merged = reopened(&later.merged_with(&copy(vec![granted.clone(), withdrawn.clone()])));
        assert_eq!(marks(&forge, &merged), [true, false, true], "padding: {with_padding}");
        assert_eq!(marks(&forge, &reopened(&merged.merged_with(&stored))), [true, false, true]);

        // And the other way round.
        let earlier = reopened(&stored.merged_with(&copy(vec![granted.clone(), withdrawn.clone()])));
        assert_eq!(marks(&forge, &earlier), [true, false, false]);
        let merged = reopened(&earlier.merged_with(&copy(vec![granted.clone(), restored.clone()])));
        assert_eq!(marks(&forge, &merged), [true, false, true], "padding: {with_padding}");
    }
}

#[test]
fn a_history_that_does_not_fit_gives_no_mark_at_all() {
    // The copy with the two later bindings also carries more than the
    // room a key at the limit has. Nothing of it is left out, so the key
    // cannot be read back, and no message of it has a mark: not the one
    // from the time without leave, and not the others on half a history.
    let Full { forge, zoe, binding, stored, .. } = full(true);
    let big = forge.user(&format!("{} <big@forge.example>", "b".repeat(70_000)), SHA256, year(2026), None);
    let both = forge.public(
        vec![zoe, big],
        vec![binding, forge.binding_without_signing(year(2024)), forge.binding(year(2025), None)],
    );
    let merged = stored.merged_with(&PgpKey::from_bytes_unnamed(&both).expect("the newer copy"));
    assert_eq!(marks(&forge, &merged), [false, false, false]);
}
