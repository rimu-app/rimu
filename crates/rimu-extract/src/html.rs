//! A small dependency-free HTML to text converter.

use crate::meta_charset::decode_by_meta_charset;
use crate::text::decode_bytes;

/// Tags whose entire content is dropped. The head is not one: its end tag may
/// be missing, so what never shows in it is dropped tag by tag.
const SKIPPED: [&str; 4] = ["script", "style", "title", "noscript"];
/// Tags that start a new line.
const BLOCK: [&str; 22] = [
    "p",
    "div",
    "br",
    "li",
    "tr",
    "table",
    "ul",
    "ol",
    "blockquote",
    "hr",
    "pre",
    "section",
    "article",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "header",
    "footer",
    "dt",
];

/// Convert HTML bytes into plain text.
///
/// Behavior: decodes the charset (the one the document names in its `<meta>`
/// tag, else a guess), drops comments, scripts, styles and the title,
/// turns block-level tags into line breaks and table cells into spaces, and
/// decodes character entities.
/// Inputs: raw HTML bytes. Returns the text (not yet whitespace-normalized).
pub fn extract_html(data: &[u8]) -> String {
    html_to_text(&decode_by_meta_charset(data).unwrap_or_else(|| decode_bytes(data)))
}

/// Convert an HTML string into text (see `extract_html`).
///
/// Inputs: the HTML source. Returns the text content.
pub fn html_to_text(html: &str) -> String {
    let lower = html.to_ascii_lowercase();
    let bytes = html.as_bytes();
    let mut out = String::with_capacity(html.len() / 2);
    let mut i = 0usize;
    while i < bytes.len() {
        let Some(rel) = html[i..].find('<') else {
            out.push_str(&decode_entities(&html[i..]));
            break;
        };
        out.push_str(&decode_entities(&html[i..i + rel]));
        i += rel;
        if lower[i..].starts_with("<!--") {
            i = lower[i + 4..].find("-->").map_or(bytes.len(), |p| i + 4 + p + 3);
            continue;
        }
        let end = tag_end(bytes, i);
        let inner = &lower[i + 1..end.min(lower.len())];
        let closing = inner.starts_with('/');
        let name: String = inner.trim_start_matches('/').chars().take_while(|c| c.is_ascii_alphanumeric()).collect();
        i = (end + 1).min(bytes.len());
        if !closing && SKIPPED.contains(&name.as_str()) && !inner.ends_with('/') {
            let close = format!("</{name}");
            i = lower[i..].find(&close).map_or(bytes.len(), |p| {
                let from = i + p;
                tag_end(bytes, from) + 1
            });
        } else if BLOCK.contains(&name.as_str()) {
            out.push('\n');
        } else if name == "td" || name == "th" {
            out.push(' ');
        }
    }
    out
}

/// Find the index of the `>` that closes the tag opening at `start`,
/// ignoring `>` inside quoted attribute values.
///
/// Inputs: the HTML bytes and the index of `<`. Returns the index of `>` or
/// the buffer length if the tag is unterminated.
fn tag_end(bytes: &[u8], start: usize) -> usize {
    let mut quote: Option<u8> = None;
    for (off, &b) in bytes[start..].iter().enumerate() {
        match (quote, b) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), _) => {}
            (None, b'"' | b'\'') => quote = Some(b),
            (None, b'>') => return start + off,
            (None, _) => {}
        }
    }
    bytes.len()
}

/// Decode HTML character references (named common ones and numeric).
///
/// Inputs: text possibly containing `&amp;`, `&#1055;`, `&#x41F;` and similar.
/// Returns the text with known references replaced; unknown ones are kept verbatim.
/// A reference body is at most 10 bytes, so only the next 11 bytes after each
/// `&` are searched for the closing `;` and the time stays linear in the input.
pub fn decode_entities(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        rest = &rest[pos..];
        let decoded = rest.as_bytes()[1..]
            .iter()
            .take(11)
            .position(|&b| b == b';')
            .and_then(|n| entity_char(&rest[1..1 + n]).map(|c| (c, n + 2)));
        match decoded {
            Some((c, used)) => {
                out.push(c);
                rest = &rest[used..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// Resolve one entity body (without `&` and `;`) to a character.
///
/// Inputs: e.g. `amp` or `#x41F`. Returns the character if known.
fn entity_char(body: &str) -> Option<char> {
    if let Some(num) = body.strip_prefix('#') {
        let code = match num.strip_prefix(['x', 'X']) {
            Some(hex) => u32::from_str_radix(hex, 16).ok()?,
            None => num.parse::<u32>().ok()?,
        };
        return char::from_u32(code).map(|c| if c == '\u{A0}' { ' ' } else { c });
    }
    Some(match body {
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "nbsp" | "ensp" | "emsp" | "thinsp" => ' ',
        // Invisible characters; newsletters pad their preheader with them.
        "zwnj" => '\u{200C}',
        "zwj" => '\u{200D}',
        "lrm" => '\u{200E}',
        "rlm" => '\u{200F}',
        "shy" => '\u{AD}',
        "copy" => '©',
        "reg" => '®',
        "trade" => '™',
        "hellip" => '…',
        "mdash" => '—',
        "ndash" => '–',
        "laquo" => '«',
        "raquo" => '»',
        "lsquo" => '‘',
        "rsquo" => '’',
        "ldquo" => '“',
        "rdquo" => '”',
        "euro" => '€',
        "bull" => '•',
        "middot" => '·',
        "deg" => '°',
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entities() {
        assert_eq!(decode_entities("a &amp; b &foo; &#65;&#x42; & c"), "a & b &foo; AB & c");
    }

    #[test]
    fn a_head_without_an_end_tag_ends_where_the_body_starts() {
        let head = "<head><meta charset=utf-8><title>Notice</title><style>p { margin: 0 }</style>";
        assert_eq!(html_to_text(&format!("<html>{head}<body lang=ZH-TW>您好</body></html>")).trim(), "您好");
        assert_eq!(html_to_text(&format!("<html>{head}</head><body>Hello</body></html>")).trim(), "Hello");
        // Neither an end tag nor a body: only what never shows is dropped.
        assert_eq!(html_to_text(&format!("<html>{head}<p>Hello</p></html>")).trim(), "Hello");
        // Another tag that starts the same way is not the body.
        assert_eq!(html_to_text("<head><title>Notice</title></head><bodyguard>Hello").trim(), "Hello");
        assert_eq!(html_to_text("<header>Hello</header>").trim(), "Hello");
    }

    #[test]
    fn invisible_entities_decode_to_their_characters() {
        assert_eq!(decode_entities("a&zwnj;b&zwj;&shy;&lrm;&rlm;"), "a\u{200C}b\u{200D}\u{AD}\u{200E}\u{200F}");
    }

    #[test]
    fn many_ampersands_decode_in_linear_time() {
        let input = "&".repeat(2 * 1024 * 1024);
        let started = std::time::Instant::now();
        let out = decode_entities(&input);
        // Quadratic time would be minutes; the margin is for a machine busy with other builds.
        assert!(started.elapsed() < std::time::Duration::from_secs(30), "took {:?}", started.elapsed());
        assert_eq!(out, input);
    }

    #[test]
    fn entity_body_length_limit_is_kept() {
        assert_eq!(decode_entities("&#000000065;"), "A");
        assert_eq!(decode_entities("&#0000000065;"), "&#0000000065;");
    }

    #[test]
    fn quoted_gt_in_attribute() {
        assert_eq!(html_to_text("<a title=\"x>y\">link</a>"), "link");
    }

    #[test]
    fn unterminated_tag_does_not_hang() {
        let _ = html_to_text("text <div class=\"x");
        let _ = html_to_text("<script>never closed");
        let _ = html_to_text("<!-- never closed");
    }
}
