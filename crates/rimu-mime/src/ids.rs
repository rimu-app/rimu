//! `Message-ID` normalization and synthesis.

/// Normalize a `Message-ID` value: trim whitespace and angle brackets.
///
/// Input: the raw header value, e.g. `<abc@example.com>`. Returns the bare id,
/// e.g. `abc@example.com`; it may be empty.
pub fn normalize_message_id(raw: &str) -> String {
    raw.trim().trim_start_matches('<').trim_end_matches('>').trim().to_string()
}

/// Build a stable id for a message that has no `Message-ID`.
///
/// Input: the raw message bytes. The id is derived from a hash of the header
/// block, so two copies of the same message get the same id. Returns an id of
/// the form `shide-<32 hex>@synthetic`.
///
/// The `shide-` prefix is the app's first name (it has been renamed twice since). It is kept byte for byte:
/// these ids are stored in the database and used to recognise copies of a
/// message and to thread it, so mail stored before the rename must keep
/// getting the id it already has.
pub fn synthetic_message_id(bytes: &[u8]) -> String {
    let header_end = memchr::memmem::find(bytes, b"\r\n\r\n")
        .or_else(|| memchr::memmem::find(bytes, b"\n\n"))
        .unwrap_or(bytes.len());
    let hash = blake3::hash(&bytes[..header_end]);
    format!("shide-{}@synthetic", &hash.to_hex()[..32])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_brackets_and_whitespace() {
        assert_eq!(normalize_message_id(" <a@b.c> "), "a@b.c");
        assert_eq!(normalize_message_id("a@b.c"), "a@b.c");
        assert_eq!(normalize_message_id("<>"), "");
    }

    #[test]
    fn synthetic_id_depends_only_on_headers() {
        let a = synthetic_message_id(b"Subject: hi\r\n\r\nbody one");
        let b = synthetic_message_id(b"Subject: hi\r\n\r\nbody two");
        let c = synthetic_message_id(b"Subject: ho\r\n\r\nbody one");
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert!(a.starts_with("shide-") && a.ends_with("@synthetic"));
    }

    /// The format is persisted: an id made before the rename to Rimu must
    /// come out the same today.
    #[test]
    fn synthetic_id_keeps_its_stored_format() {
        let id = synthetic_message_id(b"Subject: hi\r\n\r\nbody");
        let hash = blake3::hash(b"Subject: hi");
        assert_eq!(id, format!("shide-{}@synthetic", &hash.to_hex()[..32]));
    }
}
