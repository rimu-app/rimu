//! Reading a message's unsubscribe links (`List-Unsubscribe`, RFC 2369, and
//! `List-Unsubscribe-Post`, RFC 8058).
//!
//! The fields are read from the raw header block, exactly as received. Each
//! link sits inside angle brackets; links are separated by commas, and
//! whitespace (folding included) inside or between them is ignored, as is
//! anything written outside the brackets. Only `https:` and `mailto:` links
//! are kept: `http:` and every other scheme are dropped. A `mailto:` link
//! yields one recipient address and the link's subject and body, cleaned so
//! that they can be put into a message safely. Whether an `https:` link is
//! plain enough to contact (a host name, no credentials, the default port)
//! is the caller's decision: this crate does no URL parsing beyond the
//! scheme. Which link to use is decided by the caller too.

use crate::header_fields::header_values;

/// Links longer than this, in bytes, are dropped.
pub const MAX_UNSUBSCRIBE_URI_BYTES: usize = 2048;
/// At most this many bracketed links are looked at, over all
/// `List-Unsubscribe` fields together; the rest are ignored.
pub const MAX_UNSUBSCRIBE_URIS: usize = 16;
/// The longest subject taken from a `mailto:` link, in characters (the line
/// length limit of RFC 5322).
const MAX_SUBJECT_CHARS: usize = 998;
/// The longest body taken from a `mailto:` link, in bytes.
const MAX_BODY_BYTES: usize = 16 * 1024;
/// The value of `List-Unsubscribe-Post` that asks for a one-click POST.
const ONE_CLICK: &str = "List-Unsubscribe=One-Click";

/// What a message's unsubscribe fields offer.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ListUnsubscribe {
    /// The `https:` links, in the order written, with whitespace removed.
    /// Their host, port and credentials are not checked here.
    pub https: Vec<String>,
    /// The `mailto:` links that name a usable address, in the order written.
    pub mailto: Vec<UnsubscribeMail>,
    /// Whether a `List-Unsubscribe-Post` field is exactly
    /// `List-Unsubscribe=One-Click` (ignoring case and surrounding spaces).
    /// One-click needs an `https:` link besides; the caller checks that.
    pub one_click_post: bool,
}

/// The message a `mailto:` unsubscribe link asks for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnsubscribeMail {
    /// The recipient: the first address of the link's path, as written
    /// (percent-decoded, trimmed). `to`, `cc` and `bcc` fields and further
    /// addresses are ignored.
    pub address: String,
    /// The link's first `subject` field, cleaned (see [`clean_text`]); empty
    /// when it has none.
    pub subject: String,
    /// The link's first `body` field, cleaned (line breaks kept as `\n`);
    /// empty when it has none.
    pub body: String,
}

/// Read the unsubscribe fields of a raw message.
///
/// Input: the raw message; only its header block is read. Returns the
/// links found (see [`parse_list_unsubscribe`]); everything empty when the
/// message has no `List-Unsubscribe` field.
pub fn list_unsubscribe(raw: &[u8]) -> ListUnsubscribe {
    let links = header_values(raw, "List-Unsubscribe");
    let post = header_values(raw, "List-Unsubscribe-Post");
    parse_list_unsubscribe(&links, &post)
}

/// Parse unfolded `List-Unsubscribe` and `List-Unsubscribe-Post` values.
///
/// Inputs: the values of every `List-Unsubscribe` field and of every
/// `List-Unsubscribe-Post` field, in header order. The first
/// [`MAX_UNSUBSCRIBE_URIS`] bracketed links are looked at; a link longer
/// than [`MAX_UNSUBSCRIBE_URI_BYTES`] is dropped, as is every scheme other
/// than `https:` and `mailto:` (in any case) and a `mailto:` without a
/// usable address. Returns the links that remain.
pub fn parse_list_unsubscribe(links: &[String], post: &[String]) -> ListUnsubscribe {
    let mut found = ListUnsubscribe {
        one_click_post: post.iter().any(|value| value.trim().eq_ignore_ascii_case(ONE_CLICK)),
        ..ListUnsubscribe::default()
    };
    for uri in links.iter().flat_map(|value| bracketed(value)).take(MAX_UNSUBSCRIBE_URIS) {
        if uri.len() > MAX_UNSUBSCRIBE_URI_BYTES {
            continue;
        }
        if let Some(rest) = strip_scheme(&uri, "mailto:") {
            found.mailto.extend(parse_mailto(rest));
        } else if strip_scheme(&uri, "https:").is_some() {
            found.https.push(uri);
        }
    }
    found
}

/// The links inside angle brackets in one field value.
///
/// Input: the unfolded value. Returns the text between each `<` and the
/// next `>`, with all whitespace removed, in order; text outside brackets
/// is skipped and an unclosed `<` ends the list.
fn bracketed(value: &str) -> Vec<String> {
    let mut uris = Vec::new();
    let mut rest = value;
    while let Some(open) = rest.find('<') {
        let after = &rest[open + 1..];
        let Some(close) = after.find('>') else {
            break;
        };
        uris.push(after[..close].chars().filter(|c| !c.is_whitespace()).collect());
        rest = &after[close + 1..];
    }
    uris
}

/// The part of a link after its scheme.
///
/// Inputs: the link and the scheme with its colon, lower-case. Returns the
/// rest when the link starts with the scheme (ignoring ASCII case), else
/// `None`.
fn strip_scheme<'a>(uri: &'a str, scheme: &str) -> Option<&'a str> {
    let head = uri.get(..scheme.len())?;
    head.eq_ignore_ascii_case(scheme).then(|| &uri[scheme.len()..])
}

/// Read a `mailto:` link (RFC 6068).
///
/// Input: the link after `mailto:`. The recipient is the first address of
/// the path (lists are split at commas before percent-decoding); the
/// subject and body are the first `subject` and `body` fields, percent-
/// decoded as UTF-8 (`+` stays a plus sign) and cleaned; a field that is
/// not valid UTF-8 counts as empty. Returns the message, or `None` when the
/// path has no usable address (see [`usable_address`]).
fn parse_mailto(rest: &str) -> Option<UnsubscribeMail> {
    let (path, query) = rest.split_once('?').unwrap_or((rest, ""));
    let first = path.split(',').next().unwrap_or_default();
    let address = percent_decode(first)?.trim().to_string();
    if !usable_address(&address) {
        return None;
    }
    let mut subject: Option<String> = None;
    let mut body: Option<String> = None;
    for field in query.split('&') {
        let (name, value) = field.split_once('=').unwrap_or((field, ""));
        let slot = if name.eq_ignore_ascii_case("subject") {
            &mut subject
        } else if name.eq_ignore_ascii_case("body") {
            &mut body
        } else {
            continue;
        };
        if slot.is_none() {
            *slot = Some(percent_decode(value).unwrap_or_default());
        }
    }
    let subject = cap_chars(clean_text(&subject.unwrap_or_default(), false).trim(), MAX_SUBJECT_CHARS);
    let body = cap_bytes(&clean_text(&body.unwrap_or_default(), true), MAX_BODY_BYTES);
    Some(UnsubscribeMail { address, subject, body })
}

/// Whether a decoded address can be written into `To` as it is.
///
/// Input: the address. True when it has exactly one `@` with text on both
/// sides, at most 254 bytes, and no whitespace, control character,
/// invisible formatting character or character with a meaning in an
/// address header (`<>()[]\,;:"`).
fn usable_address(address: &str) -> bool {
    let Some((local, domain)) = address.split_once('@') else {
        return false;
    };
    !local.is_empty()
        && !domain.is_empty()
        && !domain.contains('@')
        && address.len() <= 254
        && !address
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || is_invisible_format(c) || "<>()[]\\,;:\"".contains(c))
}

/// Percent-decode a part of a `mailto:` link.
///
/// Input: the encoded text. Each `%` followed by two hex digits becomes that
/// byte; any other `%` and every other character (`+` included) stay as
/// written. Returns the decoded text, or `None` when the bytes are not valid
/// UTF-8.
fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        let hex = |at: usize| bytes.get(at).and_then(|b| (*b as char).to_digit(16));
        match (bytes[index], hex(index + 1), hex(index + 2)) {
            (b'%', Some(high), Some(low)) => {
                out.push((high * 16 + low) as u8);
                index += 3;
            }
            (byte, _, _) => {
                out.push(byte);
                index += 1;
            }
        }
    }
    String::from_utf8(out).ok()
}

/// Make text from a link safe to put into a message.
///
/// Inputs: the decoded text and whether line breaks are kept. `\r\n` and a
/// lone `\r` count as a line break; a line break becomes `\n` when kept and
/// a space otherwise. Every other control character (tabs included) and
/// every invisible formatting character (see [`is_invisible_format`]) is
/// removed. Returns the cleaned text.
fn clean_text(text: &str, keep_line_breaks: bool) -> String {
    let break_as = if keep_line_breaks { '\n' } else { ' ' };
    text.replace("\r\n", "\n")
        .replace('\r', "\n")
        .chars()
        .filter_map(|c| match c {
            '\n' => Some(break_as),
            c if c.is_control() || is_invisible_format(c) => None,
            c => Some(c),
        })
        .collect()
}

/// Whether a character is invisible formatting that can hide or reorder
/// text: the soft hyphen, the Arabic letter mark, the Mongolian vowel
/// separator, zero-width spaces and joiners, the directional marks,
/// embeddings, overrides and isolates, the word joiner and invisible
/// operators, the deprecated format characters, the byte order mark, the
/// interlinear annotation characters and the tag characters.
///
/// Input: the character. Returns whether it is one of those.
fn is_invisible_format(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{061C}'
            | '\u{180E}'
            | '\u{200B}'..='\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{206F}'
            | '\u{FEFF}'
            | '\u{FFF9}'..='\u{FFFB}'
            | '\u{E0000}'..='\u{E007F}'
    )
}

/// Cut text to a number of characters.
///
/// Inputs: the text and the limit. Returns at most `limit` characters.
fn cap_chars(text: &str, limit: usize) -> String {
    text.chars().take(limit).collect()
}

/// Cut text to a number of bytes without splitting a character.
///
/// Inputs: the text and the limit. Returns the longest prefix of at most
/// `limit` bytes that ends on a character boundary.
fn cap_bytes(text: &str, limit: usize) -> String {
    let mut end = text.len().min(limit);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Parse one `List-Unsubscribe` value with an optional `List-Unsubscribe-Post` value.
    fn parse(links: &str, post: Option<&str>) -> ListUnsubscribe {
        let post: Vec<String> = post.into_iter().map(str::to_string).collect();
        parse_list_unsubscribe(&[links.to_string()], &post)
    }

    /// A mail link's expected contents.
    fn mail(address: &str, subject: &str, body: &str) -> UnsubscribeMail {
        UnsubscribeMail { address: address.into(), subject: subject.into(), body: body.into() }
    }

    #[test]
    fn reads_both_fields_from_the_raw_header() {
        let raw = b"From: news@example.com\r\nList-Unsubscribe: <mailto:leave@example.com?subject=stop>,\r\n \
            <https://example.com/u/1>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n\r\nBody\r\n";
        let found = list_unsubscribe(raw);
        assert_eq!(found.https, ["https://example.com/u/1"]);
        assert_eq!(found.mailto, [mail("leave@example.com", "stop", "")]);
        assert!(found.one_click_post);
        assert_eq!(list_unsubscribe(b"From: a@b.c\r\n\r\nList-Unsubscribe: <https://x.example/>"), Default::default());
    }

    #[test]
    fn keeps_https_and_mailto_only_in_order_and_ignores_text_outside_brackets() {
        let found = parse(
            "(comment) <http://plain.example/u>, <HTTPS://Example.com/a>, <ftp://x/y>, junk <javascript:alert(1)>, \
             <https://example.com/ b>, <MAILTO:a@example.com>",
            None,
        );
        assert_eq!(found.https, ["HTTPS://Example.com/a", "https://example.com/b"]);
        assert_eq!(found.mailto, [mail("a@example.com", "", "")]);
        assert!(!found.one_click_post);
        assert_eq!(parse("https://example.com/no-brackets", None), Default::default());
        assert_eq!(parse("<https://example.com/unclosed", None), Default::default());
    }

    #[test]
    fn one_click_needs_the_exact_post_value() {
        assert!(parse("<https://e.com/u>", Some("  list-unsubscribe=one-click ")).one_click_post);
        assert!(!parse("<https://e.com/u>", Some("List-Unsubscribe=One-Click; x=y")).one_click_post);
        assert!(!parse("<https://e.com/u>", Some("")).one_click_post);
        assert!(!parse("<https://e.com/u>", None).one_click_post);
    }

    #[test]
    fn caps_link_length_and_count() {
        let long = format!("<https://example.com/{}>", "a".repeat(MAX_UNSUBSCRIBE_URI_BYTES));
        let fits = format!("<https://example.com/{}>", "a".repeat(MAX_UNSUBSCRIBE_URI_BYTES - 20));
        assert!(parse(&long, None).https.is_empty());
        assert_eq!(parse(&fits, None).https.len(), 1);

        let many: Vec<String> = (0..20).map(|n| format!("<ftp://x/{n}>")).collect();
        let late = format!("{}, <https://example.com/late>", many.join(", "));
        assert!(parse(&late, None).https.is_empty(), "only the first 16 links are looked at");
        let values: Vec<String> = (0..20).map(|n| format!("<https://e.com/{n}>")).collect();
        assert_eq!(parse_list_unsubscribe(&values, &[]).https.len(), MAX_UNSUBSCRIBE_URIS, "across fields too");
    }

    #[test]
    fn mailto_takes_the_first_path_address_and_the_first_subject_and_body() {
        let found = parse(
            "<mailto:first@example.com,second@example.com?to=evil@example.com&cc=x@example.com&bcc=y@example.com\
             &Subject=Un%20sub+scribe&subject=second&BODY=line%201%0D%0Aline%202&body=other>",
            None,
        );
        assert_eq!(found.mailto, [mail("first@example.com", "Un sub+scribe", "line 1\nline 2")]);
        assert_eq!(parse("<mailto:a%40example.com>", None).mailto, [mail("a@example.com", "", "")]);
        assert_eq!(parse("<mailto:a@example.com?subject>", None).mailto, [mail("a@example.com", "", "")]);
    }

    #[test]
    fn mailto_without_a_usable_address_is_dropped() {
        for link in [
            "<mailto:>",
            "<mailto:?to=a@example.com>",
            "<mailto:nobody>",
            "<mailto:a@b@example.com>",
            "<mailto:@example.com>",
            "<mailto:a@>",
            "<mailto:a%20b@example.com>",
            "<mailto:a%0D%0ABcc:x@example.com@example.com>",
            "<mailto:%22a%22@example.com>",
            "<mailto:a%E2%80%AE@example.com>",
            "<mailto:a%FF@example.com>",
        ] {
            assert!(parse(link, None).mailto.is_empty(), "{link}");
        }
    }

    #[test]
    fn mailto_text_is_cleaned_and_capped() {
        let found = parse(
            "<mailto:a@example.com?subject=%E2%80%AEevil%0D%0ABcc:%20x%09y%00&body=a%E2%80%8Bb%0Dc%07d%FF>",
            None,
        );
        assert_eq!(found.mailto, [mail("a@example.com", "evil Bcc: xy", "")], "a body not in UTF-8 is dropped");
        let found = parse("<mailto:a@example.com?body=a%E2%80%8Bb%0Dc%07d>", None);
        assert_eq!(found.mailto[0].body, "ab\ncd");

        let subject = format!("<mailto:a@example.com?subject={}>", "é".repeat(1000));
        assert_eq!(parse(&subject, None).mailto[0].subject.chars().count(), MAX_SUBJECT_CHARS);
        let body = format!("<mailto:a@example.com?body={}>", "b".repeat(1900));
        assert_eq!(parse(&body, None).mailto[0].body.len(), 1900);
        assert_eq!(cap_bytes(&"é".repeat(10), 5), "éé");
        assert_eq!(cap_bytes("abc", MAX_BODY_BYTES), "abc");
    }

    #[test]
    fn percent_decoding_leaves_malformed_escapes() {
        assert_eq!(percent_decode("100%+%2B%zz%4").as_deref(), Some("100%++%zz%4"));
        assert_eq!(percent_decode("%C3%A9").as_deref(), Some("é"));
        assert_eq!(percent_decode("%C3"), None);
    }
}
