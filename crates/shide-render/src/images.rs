//! Counting remote images, removing tracking pixels, and standing a
//! placeholder in for each blocked image.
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

use crate::document::escape_html;
use crate::sanitize::RemoteContent;
use crate::url::{is_remote_url, normalize};

/// What the remote-image pass found in a message body.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub(crate) struct RemoteImages {
    /// Remote images that are shown once remote content is allowed.
    pub images: u32,
    /// Tracking pixels, removed from the body.
    pub trackers: u32,
}

/// Removes tracking pixels from a sanitized body, counts remote images and,
/// under the blocking policy, replaces each remote image with a placeholder.
///
/// Inputs: the sanitizer's output and the remote-content policy. Returns the
/// body without tracker `<img>` tags (and, when blocking, with a
/// [`blocked_placeholder`] in place of every other remote image), and the
/// counts.
pub(crate) fn strip_trackers(body: &str, policy: RemoteContent) -> (String, RemoteImages) {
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
                match policy {
                    RemoteContent::Block => {
                        let src = value("src").unwrap_or_default();
                        out.push_str(&blocked_placeholder(src, value("alt"), value("width"), value("height")));
                        cursor = end;
                        continue;
                    }
                    RemoteContent::Allow => {}
                }
            }
        }
        out.push_str(tag);
        cursor = end;
    }
    out.push_str(&body[cursor..]);
    (out, found)
}

/// The folded "image" icon of the design, drawn inline; colours come from the
/// base stylesheet (`.shide-blocked`).
const BLOCKED_ICON: &str = "<svg width=\"20\" height=\"20\" viewBox=\"0 0 16 16\" aria-hidden=\"true\">\
<path class=\"f\" transform=\"translate(1.5 7.5)\" d=\"M0 4L4 0L7 3L9 1L13 4.5L13 6L0 6Z\"/>\
<path class=\"l\" transform=\"translate(1.5 2.5)\" d=\"M0 9L4 5L7 8L9 6L13 9.5M0 0L13 0L13 11L0 11ZM9 1.5L10.3 2.8L9 4.1L7.7 2.8Z\"/></svg>";

/// Narrowest declared box that still shows the caption, in pixels.
const CAPTION_MIN_WIDTH: u32 = 160;
/// Lowest declared box that still shows the caption under the icon, in pixels.
const CAPTION_MIN_HEIGHT: u32 = 48;
/// Smallest declared side that still shows the 20 px icon, in pixels.
const ICON_MIN_SIDE: u32 = 24;

/// The box shown where a blocked remote image would be.
///
/// Inputs: the image's source URL and its `alt`, `width` and `height`
/// attribute values when present. The box takes the declared pixel size when
/// both dimensions are declared (the stylesheet caps it to the content
/// width), otherwise the full width and 48 px. Its caption reads
/// `<file name> · blocked from <host>`; without a file name in the URL the
/// `alt` text stands in, and without that the word "Image". A declared box
/// too small for them drops the caption, then the icon. Returns HTML with
/// everything escaped.
fn blocked_placeholder(src: &str, alt: Option<&str>, width: Option<&str>, height: Option<&str>) -> String {
    let (name, host) = name_and_host(src);
    let label = match (name.is_empty(), alt.map(str::trim).filter(|alt| !alt.is_empty())) {
        (false, _) => name,
        (true, Some(alt)) => alt.to_string(),
        (true, None) => "Image".to_string(),
    };
    // A declared box too small for the caption shows the icon alone, and one
    // too small for the icon shows just the box.
    let (size, fits_caption, fits_icon) = match (width.and_then(pixels), height.and_then(pixels)) {
        (Some(width), Some(height)) => (
            format!(" style=\"width:{width}px;height:{height}px\""),
            width >= CAPTION_MIN_WIDTH && height >= CAPTION_MIN_HEIGHT,
            width >= ICON_MIN_SIDE && height >= ICON_MIN_SIDE,
        ),
        // Without a declared size the box fills the width it is given; the
        // minimum keeps it visible in a table cell that has nothing else.
        (Some(_), None) | (None, Some(_)) | (None, None) => (" style=\"min-width:48px\"".to_string(), true, true),
    };
    let icon = if fits_icon { BLOCKED_ICON } else { "" };
    let caption = if fits_caption {
        format!("<span>{} · blocked from {}</span>", escape_html(&label), escape_html(&host))
    } else {
        String::new()
    };
    // The icon and caption sit in an absolutely positioned layer, so a long
    // caption never widens the box or the table cell around it.
    format!("<div class=\"shide-blocked\"{size}><div>{icon}{caption}</div></div>")
}

/// The file name and the host of an image URL.
///
/// Input: an `http(s)` URL. Returns the last path segment (without query or
/// fragment; empty when the path ends in `/`) and the host without userinfo
/// or port.
fn name_and_host(src: &str) -> (String, String) {
    let cleaned = normalize(src);
    let after_scheme = cleaned.split_once("//").map_or(cleaned.as_str(), |(_, rest)| rest);
    let (authority, path) = after_scheme.split_once('/').unwrap_or((after_scheme, ""));
    let authority = authority.split(['?', '#']).next().unwrap_or_default();
    let host = authority.rsplit_once('@').map_or(authority, |(_, host)| host);
    let host = host.split(':').next().unwrap_or_default();
    let path = path.split(['?', '#']).next().unwrap_or_default();
    let name = path.rsplit('/').next().unwrap_or_default();
    (name.to_string(), host.to_string())
}

/// A declared length as whole pixels, when it is a plain positive number
/// (`600`, `600px`); percentages and other units give `None`.
fn pixels(length: &str) -> Option<u32> {
    let trimmed = length.trim().to_ascii_lowercase();
    let number = trimmed.strip_suffix("px").unwrap_or(&trimmed).trim();
    number.parse::<f32>().ok().filter(|n| *n >= 1.0 && *n <= 10_000.0).map(|n| n.round() as u32)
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
    fn names_hosts_and_sizes() {
        assert_eq!(
            name_and_host("https://user@cdn.ruiz.dev:8443/a/roadmap-q1.png?v=2#x"),
            ("roadmap-q1.png".to_string(), "cdn.ruiz.dev".to_string())
        );
        assert_eq!(name_and_host("http://t.example/"), (String::new(), "t.example".to_string()));
        assert_eq!(name_and_host("https://t.example"), (String::new(), "t.example".to_string()));
        assert_eq!((pixels("600"), pixels(" 48PX "), pixels("100%"), pixels("0")), (Some(600), Some(48), None, None));
    }

    #[test]
    fn style_text_is_left_alone() {
        let body = "<style>/* <img src=\"https://t/p.gif\" width=\"1\"> */</style><p>x</p>";
        let (out, found) = strip_trackers(body, RemoteContent::Block);
        assert_eq!(out, body);
        assert_eq!(found, RemoteImages::default());
    }
}
