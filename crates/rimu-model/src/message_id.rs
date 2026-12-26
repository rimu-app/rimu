//! `Message-ID`s as Rimu keeps and compares them.

/// What stands after the header hash in the id of a message without one.
const SYNTHETIC_END: &str = "@synthetic";
/// The length of the header hash in such an id, in hex digits.
const HASH_DIGITS: usize = 32;

/// The id Rimu gives a message that has no `Message-ID`.
///
/// Input: the first 32 hex digits, in lower case, of the hash of its header.
/// Returns `rimu-<hash>@synthetic`. These ids are stored, and written into
/// the `References` of replies, so a new form needs a change to
/// [`message_id_as_kept`] and a migration of the stored ones.
pub fn synthetic_message_id(hash: &str) -> String {
    format!("rimu-{hash}{SYNTHETIC_END}")
}

/// The part of a synthetic id that is the same whichever version made it.
///
/// Input: an id without angle brackets. A synthetic one is
/// `<word>-<32 hex digits>@synthetic`, with a word of lower-case ASCII
/// letters that differed between versions. Returns what follows the word,
/// from the `-` on; `None` for every other id.
pub fn synthetic_id_tail(id: &str) -> Option<&str> {
    let (word, hash) = id.strip_suffix(SYNTHETIC_END)?.split_once('-')?;
    let is_word = !word.is_empty() && word.bytes().all(|b| b.is_ascii_lowercase());
    let is_hash = hash.len() == HASH_DIGITS && hash.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    (is_word && is_hash).then(|| &id[word.len()..])
}

/// A `Message-ID` as Rimu keeps it, to compare it with others.
///
/// Input: an id from a header, an IMAP answer or a backup, with or without
/// spaces and angle brackets around it. Returns the bare id, which may be
/// empty. An id that an earlier version made for a message without one comes
/// out in the present form ([`synthetic_message_id`]); every other id is as
/// it was written.
pub fn message_id_as_kept(raw: &str) -> String {
    let id = raw.trim().trim_start_matches('<').trim_end_matches('>').trim();
    match synthetic_id_tail(id) {
        Some(tail) => synthetic_message_id(&tail[1..=HASH_DIGITS]),
        None => id.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A header hash.
    const HASH: &str = "0123456789abcdef0123456789abcdef";

    #[test]
    fn an_id_is_kept_bare_and_as_written() {
        assert_eq!(message_id_as_kept(" <A.b-1@Example.com> "), "A.b-1@Example.com");
        assert_eq!(message_id_as_kept("a@b.c"), "a@b.c");
        assert_eq!(message_id_as_kept("<>"), "");
    }

    #[test]
    fn synthetic_ids_of_every_version_are_one() {
        let now = synthetic_message_id(HASH);
        assert_eq!(now, format!("rimu-{HASH}@synthetic"));
        for id in [now.clone(), format!("former-{HASH}@synthetic"), format!(" <x-{HASH}@synthetic>")] {
            assert_eq!(message_id_as_kept(&id), now, "{id}");
        }
        assert_eq!(synthetic_id_tail(&format!("former-{HASH}@synthetic")), Some(format!("-{HASH}@synthetic").as_str()));
    }

    #[test]
    fn no_other_id_is_taken_for_a_synthetic_one() {
        for id in [
            format!("Former-{HASH}@synthetic"),
            format!("two-words-{HASH}@synthetic"),
            format!("v2-{HASH}@synthetic"),
            format!("-{HASH}@synthetic"),
            format!("{HASH}@synthetic"),
            format!("former-{}@synthetic", HASH.to_uppercase()),
            format!("former-{}@synthetic", &HASH[1..]),
            format!("former-{HASH}0@synthetic"),
            format!("former-{HASH}@synthetic.example"),
            format!("former-{HASH}@example.com"),
            "rimu-draft-0123456789abcdef01234567@example.com".to_string(),
        ] {
            assert_eq!(synthetic_id_tail(&id), None, "{id}");
            assert_eq!(message_id_as_kept(&id), id);
        }
    }
}
