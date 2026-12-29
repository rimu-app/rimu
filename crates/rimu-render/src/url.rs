//! Small URL helpers shared by the sanitizer and the Markdown renderer.
//!
//! These intentionally mirror how browsers normalise a URL *before* looking at
//! its scheme (strip surrounding control characters and spaces, drop tabs and
//! newlines anywhere), so `jav&#x09;ascript:` style obfuscation is seen for
//! what it is.

/// Scheme prefix of the custom URL scheme the app serves inline images from.
pub const CID_SCHEME: &str = "rimu-cid";

/// Normalises a URL string the way a browser does before scheme detection.
///
/// Removes ASCII tab, CR and LF anywhere and trims leading and trailing ASCII
/// control characters and spaces. Returns the cleaned string.
pub(crate) fn normalize(value: &str) -> String {
    let stripped: String = value.chars().filter(|c| !matches!(c, '\t' | '\n' | '\r')).collect();
    stripped.trim_matches(|c: char| c.is_ascii_control() || c == ' ').to_string()
}

/// Returns the lowercase scheme of `value`, or `None` for a relative URL.
///
/// Inputs: any attribute value. A value such as `#top`, `/x` or `a/b:c` has no
/// scheme. Output: `Some("https")` for `HTTPS://x`, `None` for `//host/x`.
pub(crate) fn scheme_of(value: &str) -> Option<String> {
    let cleaned = normalize(value);
    let end = cleaned.find([':', '/', '?', '#'])?;
    if end > 0 && cleaned.as_bytes()[end] == b':' {
        Some(cleaned[..end].to_ascii_lowercase())
    } else {
        None
    }
}

/// Returns true when `value` points at the network (`http`, `https` or a
/// protocol-relative `//host` URL).
pub(crate) fn is_remote_url(value: &str) -> bool {
    match scheme_of(value).as_deref() {
        Some("http") | Some("https") => true,
        Some(_) => false,
        None => normalize(value).starts_with("//"),
    }
}

/// Returns true when `value` is a `cid:` reference (case-insensitive scheme).
pub(crate) fn is_cid_url(value: &str) -> bool {
    scheme_of(value).as_deref() == Some("cid")
}

/// Returns true when `value` is a `data:image/...` URL.
pub(crate) fn is_data_image(value: &str) -> bool {
    scheme_of(value).as_deref() == Some("data") && normalize(value)[5..].to_ascii_lowercase().starts_with("image/")
}

/// Rewrites `cid:<id>` to `rimu-cid:<percent-encoded id>`.
///
/// The id is percent-decoded first (so already-encoded input is not encoded
/// twice) and then every byte outside `A-Za-z0-9-._~` is percent-encoded. The
/// app decodes exactly once. Input must satisfy [`is_cid_url`].
pub(crate) fn cid_to_local(value: &str) -> String {
    let cleaned = normalize(value);
    let id = percent_decode(&cleaned[4..]);
    format!("{CID_SCHEME}:{}", percent_encode(&id))
}

/// Normalises a `cid:` reference for a message that is sent on.
///
/// The id is percent-decoded and encoded again exactly as [`cid_to_local`]
/// does, but the scheme stays `cid:`, so the recipient's mail program finds
/// the inline part. Input must satisfy [`is_cid_url`]. Returns the URL and
/// the decoded content id (invalid UTF-8 replaced), which names the part.
pub(crate) fn cid_for_sending(value: &str) -> (String, String) {
    let cleaned = normalize(value);
    let id = percent_decode(&cleaned[4..]);
    (format!("cid:{}", percent_encode(&id)), String::from_utf8_lossy(&id).into_owned())
}

/// Percent-decodes `input`; malformed escapes are kept literally.
pub(crate) fn percent_decode(input: &str) -> Vec<u8> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok();
            if let Some(v) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    out
}

/// Percent-encodes every byte outside the RFC 3986 unreserved set.
fn percent_encode(input: &[u8]) -> String {
    let mut out = String::with_capacity(input.len());
    for &b in input {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scheme_detection_sees_through_obfuscation() {
        assert_eq!(scheme_of(" \tJava\nScript:alert(1)").as_deref(), Some("javascript"));
        assert_eq!(scheme_of("#frag:x"), None);
        assert_eq!(scheme_of("//host/x"), None);
        assert!(is_remote_url("//host/x"));
        assert!(is_remote_url(" HTTPS://x"));
        assert!(!is_remote_url("cid:a"));
    }

    #[test]
    fn cid_is_encoded_once() {
        assert_eq!(cid_to_local("cid:a@b.c"), "rimu-cid:a%40b.c");
        assert_eq!(cid_to_local("CID:a%40b.c"), "rimu-cid:a%40b.c");
        assert_eq!(cid_to_local("cid:x y"), "rimu-cid:x%20y");
        assert_eq!(cid_to_local("cid:%"), "rimu-cid:%25");
    }

    #[test]
    fn cid_for_sending_keeps_the_scheme_and_names_the_part() {
        assert_eq!(cid_for_sending("CID:a%40b.c"), ("cid:a%40b.c".to_string(), "a@b.c".to_string()));
        assert_eq!(cid_for_sending(" cid:x y\n"), ("cid:x%20y".to_string(), "x y".to_string()));
    }

    #[test]
    fn data_images_are_recognised() {
        assert!(is_data_image("data:image/png;base64,AAA"));
        assert!(!is_data_image("data:text/html,<b>"));
    }
}
