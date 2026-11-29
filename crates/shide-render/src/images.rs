//! Counting remote images and removing tracking pixels.
//!
//! Works on the sanitizer's output (serializer HTML: attribute values are
//! always double-quoted with `"` escaped, text is escaped, and only `<style>`
//! holds raw text), so a small tag scanner is enough.
//!
//! A tracker is a remote `<img>` nobody is meant to see: declared 1 px or
//! smaller in either dimension, or hidden by its own `style`. Trackers are
//! removed whatever the remote-content policy is. Known limit: there is no
//! list of tracking hosts, so a tracker that declares a normal size (or none)
//! counts as an image.

use crate::url::is_remote_url;

/// What the remote-image pass found in a message body.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub(crate) struct RemoteImages {
    /// Remote images that are shown once remote content is allowed.
    pub images: u32,
    /// Tracking pixels, removed from the body.
    pub trackers: u32,
}

/// Removes tracking pixels from a sanitized body and counts remote images.
///
/// Input: the sanitizer's output. Returns the body without tracker `<img>`
/// tags, and the counts.
pub(crate) fn strip_trackers(body: &str) -> (String, RemoteImages) {
    let lower = body.to_ascii_lowercase();
    let mut out = String::with_capacity(body.len());
    let mut found = RemoteImages::default();
    let mut cursor = 0;
    while let Some(offset) = lower[cursor..].find('<') {
        let start = cursor + offset;
        out.push_str(&body[cursor..start]);
        if lower[start..].starts_with("<style") {
            // Raw text: copy through the closing tag untouched.
            let end = lower[start..].find("</style").map_or(body.len(), |i| start + i);
            out.push_str(&body[start..end]);
            cursor = end;
            if cursor < body.len() {
                out.push('<');
                cursor += 1;
            }
            continue;
        }
        let end = tag_end(body, start);
        let tag = &body[start..end];
        if is_img_tag(&lower[start..end]) {
            let attributes = attributes_of(tag);
            let value = |name: &str| attributes.iter().find(|(n, _)| n == name).map(|(_, v)| v.as_str());
            if value("src").is_some_and(is_remote_url) {
                if is_tracker(value("width"), value("height"), value("style")) {
                    found.trackers += 1;
                    cursor = end;
                    continue;
                }
                found.images += 1;
            }
        }
        out.push_str(tag);
        cursor = end;
    }
    out.push_str(&body[cursor..]);
    (out, found)
}

/// Whether a lowercased tag is an `<img>` start tag.
fn is_img_tag(lower_tag: &str) -> bool {
    lower_tag
        .strip_prefix("<img")
        .is_some_and(|rest| rest.starts_with(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/'))
}

/// The index just past the `>` that closes the tag starting at `start`.
///
/// A `>` inside a double-quoted attribute value does not close the tag.
/// Returns the end of `body` for an unterminated tag.
fn tag_end(body: &str, start: usize) -> usize {
    let mut quoted = false;
    for (i, c) in body[start..].char_indices() {
        match c {
            '"' => quoted = !quoted,
            '>' if !quoted => return start + i + 1,
            _ => {}
        }
    }
    body.len()
}

/// The attributes of a serialized start tag: lowercase names and unescaped values.
///
/// Input: the whole tag, `<name a="b" c>`. Attributes without a value get an
/// empty one.
fn attributes_of(tag: &str) -> Vec<(String, String)> {
    let inner = tag.trim_start_matches('<').trim_end_matches('>').trim_end_matches('/');
    let mut rest = inner.split_once(|c: char| c.is_ascii_whitespace()).map_or("", |(_, r)| r);
    let mut attributes = Vec::new();
    loop {
        rest = rest.trim_start();
        if rest.is_empty() {
            return attributes;
        }
        let name_end = rest.find(|c: char| c == '=' || c.is_ascii_whitespace()).unwrap_or(rest.len());
        let name = rest[..name_end].to_ascii_lowercase();
        rest = &rest[name_end..];
        let mut value = String::new();
        if let Some(after) = rest.strip_prefix("=\"") {
            let close = after.find('"').unwrap_or(after.len());
            value = unescape(&after[..close]);
            rest = after.get(close + 1..).unwrap_or("");
        } else if let Some(after) = rest.strip_prefix('=') {
            let close = after.find(|c: char| c.is_ascii_whitespace()).unwrap_or(after.len());
            value = unescape(&after[..close]);
            rest = &after[close..];
        }
        if !name.is_empty() {
            attributes.push((name, value));
        }
    }
}

/// Undoes the serializer's attribute escaping.
fn unescape(value: &str) -> String {
    value
        .replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", "\u{a0}")
        .replace("&amp;", "&")
}

/// Whether an image with these attributes is a tracking pixel.
///
/// Inputs: the `width`, `height` and `style` attribute values, when present.
fn is_tracker(width: Option<&str>, height: Option<&str>, style: Option<&str>) -> bool {
    width.is_some_and(is_tiny) || height.is_some_and(is_tiny) || style.is_some_and(style_hides)
}

/// Whether a length is 1 px or less (`0`, `1`, `1px`, `0.5px`).
fn is_tiny(length: &str) -> bool {
    let trimmed = length.trim().to_ascii_lowercase();
    let number = trimmed.strip_suffix("px").unwrap_or(&trimmed).trim();
    number.parse::<f32>().is_ok_and(|n| n <= 1.0)
}

/// Whether an inline style hides the element or makes it 1 px or smaller.
fn style_hides(style: &str) -> bool {
    style.split(';').filter_map(|declaration| declaration.split_once(':')).any(|(property, value)| {
        let property = property.trim().to_ascii_lowercase();
        let value = value.trim().to_ascii_lowercase();
        let value = value.trim_end_matches("!important").trim();
        // Property names are an open set: anything else says nothing about tracking.
        match property.as_str() {
            "display" => value == "none",
            "visibility" => value == "hidden",
            "opacity" => value.parse::<f32>().is_ok_and(|n| n == 0.0),
            "width" | "height" | "max-width" | "max-height" => is_tiny(value),
            _ => false,
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tiny_lengths() {
        for tiny in ["0", "1", "1px", " 1PX ", "0.5px"] {
            assert!(is_tiny(tiny), "{tiny}");
        }
        for normal in ["2", "100%", "auto", "600", ""] {
            assert!(!is_tiny(normal), "{normal}");
        }
    }

    #[test]
    fn attributes_are_parsed_and_unescaped() {
        let attributes = attributes_of("<img src=\"https://x/a?b=1&amp;c=2\" alt=\"a &gt; b\" hidden width=\"1\">");
        assert_eq!(
            attributes,
            [("src", "https://x/a?b=1&c=2"), ("alt", "a > b"), ("hidden", ""), ("width", "1")]
                .map(|(n, v)| (n.to_string(), v.to_string()))
        );
    }

    #[test]
    fn style_text_is_left_alone() {
        let body = "<style>/* <img src=\"https://t/p.gif\" width=\"1\"> */</style><p>x</p>";
        let (out, found) = strip_trackers(body);
        assert_eq!(out, body);
        assert_eq!(found, RemoteImages::default());
    }
}
