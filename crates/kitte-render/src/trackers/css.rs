//! Removing known-tracker URLs from CSS text.
//!
//! The sanitizer keeps `style` attributes and `<style>` blocks, and under
//! "Load remote content" the CSP lets CSS load images (`background:
//! url(...)`, `image-set(...)`). A tracker URL found there is replaced by
//! [`INERT_URL`], an empty `data:` URL that loads nothing from the network.
//!
//! A URL is recognised where the text has `http://` or `https://`, or a
//! protocol-relative `//` right after `url(` (quotes and spaces allowed in
//! between). It ends at whitespace, a quote, `)`, `;`, `,`, `}`, `<`, `>`
//! or, in attribute text, an entity (`&quot;`). Known limit: CSS escapes
//! (`\68 ttps:`) are not decoded, so an escaped tracker URL is not seen; the
//! CSP still blocks it unless remote content is allowed.

use super::list::TrackerList;

/// What a tracker URL in CSS is replaced with.
pub(crate) const INERT_URL: &str = "data:,";

/// Replace every known-tracker URL in CSS text.
///
/// Inputs: the CSS text, whether it is attribute text from the serializer
/// (so `&amp;` and `&quot;` are escaped and must be read through), and the
/// list. Returns the text with tracker URLs replaced by [`INERT_URL`] and,
/// for each replaced URL in order, its vendor and the URL as the browser
/// would read it.
pub(crate) fn neutralize_css<'l>(css: &str, escaped: bool, list: &'l TrackerList) -> (String, Vec<(&'l str, String)>) {
    let lower = css.to_ascii_lowercase();
    let mut out = String::with_capacity(css.len());
    let mut vendors = Vec::new();
    let mut cursor = 0;
    let mut search = 0;
    while let Some(found) = lower[search..].find("//") {
        let slashes = search + found;
        search = slashes + 2;
        let Some(start) = url_start(&lower, slashes, escaped) else {
            continue;
        };
        if start < cursor {
            continue;
        }
        let end = url_end(&lower, slashes + 2, escaped);
        let token = &css[start..end];
        let url = if escaped { unescape(token) } else { token.to_string() };
        if let Some(vendor) = list.vendor_for(&url) {
            out.push_str(&css[cursor..start]);
            out.push_str(INERT_URL);
            vendors.push((vendor, url));
            cursor = end;
        }
        search = search.max(end);
    }
    out.push_str(&css[cursor..]);
    (out, vendors)
}

/// Where the URL around a `//` begins, if it is a URL worth checking.
///
/// Inputs: the lower-cased text, the index of the `//`, and whether the text
/// is escaped attribute text. Returns the index of `http:`/`https:` before
/// the slashes, or of the slashes themselves when they follow `url(` (with
/// optional spaces and quotes); `None` otherwise.
fn url_start(lower: &str, slashes: usize, escaped: bool) -> Option<usize> {
    let before = &lower[..slashes];
    for scheme in ["https:", "http:"] {
        if before.ends_with(scheme) {
            return Some(slashes - scheme.len());
        }
    }
    let mut rest = before;
    loop {
        let trimmed = rest.trim_end_matches([' ', '\t', '\n', '\'', '"']);
        let trimmed = if escaped { trimmed.strip_suffix("&quot;").unwrap_or(trimmed) } else { trimmed };
        if trimmed.len() == rest.len() {
            break;
        }
        rest = trimmed;
    }
    rest.ends_with("url(").then_some(slashes)
}

/// Where a URL that continues at `from` ends.
///
/// Inputs: the lower-cased text, the index just after the `//`, and whether
/// the text is escaped attribute text. Returns the index of the first
/// terminator (or the end of the text).
fn url_end(lower: &str, from: usize, escaped: bool) -> usize {
    let bytes = lower.as_bytes();
    let mut i = from;
    while i < bytes.len() {
        if escaped && bytes[i] == b'&' {
            if lower[i..].starts_with("&quot;") {
                return i;
            }
            // Another entity (`&amp;`) is part of the URL: step over it whole,
            // so its `;` does not end the URL.
            i += lower[i..].find(';').filter(|semicolon| *semicolon <= 8).map_or(1, |semicolon| semicolon + 1);
            continue;
        }
        if matches!(bytes[i], b' ' | b'\t' | b'\n' | b'\r' | b'\'' | b'"' | b')' | b';' | b',' | b'}' | b'<' | b'>') {
            return i;
        }
        i += 1;
    }
    bytes.len()
}

/// Read serializer-escaped attribute text as the browser will.
///
/// Input: the escaped text. Returns it with `&quot;`, `&lt;`, `&gt;`,
/// `&nbsp;` and `&amp;` decoded.
fn unescape(text: &str) -> String {
    text.replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", "\u{a0}")
        .replace("&amp;", "&")
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A list naming one tracker host.
    ///
    /// Returns the list.
    fn list() -> TrackerList {
        TrackerList::parse("kitte-tracker-list 1\nrevision 1\nupdated 2026-12-01\nvendor T\nmatch t.example/o\n")
            .unwrap()
    }

    #[test]
    fn tracker_urls_in_css_are_replaced() {
        let list = list();
        let (css, vendors) = neutralize_css(
            "a{background:url(https://t.example/o?a=1)} b{background:URL( '//x.t.example/o/2' )} c{background:url(https://cdn.example/o.png)}",
            false,
            &list,
        );
        assert_eq!(
            css,
            "a{background:url(data:,)} b{background:URL( 'data:,' )} c{background:url(https://cdn.example/o.png)}"
        );
        let names: Vec<&str> = vendors.iter().map(|(vendor, _)| *vendor).collect();
        assert_eq!(names, ["T", "T"]);
        assert_eq!(vendors[1].1, "//x.t.example/o/2");
    }

    #[test]
    fn escaped_attribute_text_is_read_through() {
        let list = list();
        let (css, vendors) = neutralize_css("background:url(&quot;https://t.example/o?a=1&amp;b=2&quot;)", true, &list);
        assert_eq!(css, "background:url(&quot;data:,&quot;)");
        assert_eq!(vendors, [("T", "https://t.example/o?a=1&b=2".to_string())]);
        let plain = "color:red; content:'see //t.example/o'";
        assert_eq!(neutralize_css(plain, true, &list), (plain.to_string(), vec![]), "a bare // is not a URL");
    }
}
