//! Counting remote images, removing trackers, and standing a placeholder
//! in for each blocked image.
//!
//! Works on the sanitizer's output (serializer HTML: attribute values are
//! always double-quoted with `"` escaped, text is escaped, and only `<style>`
//! holds raw text), so a small tag scanner is enough.
//!
//! A tracker is either a known one, a remote reference whose URL matches the
//! [`TrackerList`] (an `<img>` source, a `background` attribute, or a URL in
//! CSS), or a tracking pixel: a remote `<img>` nobody is meant to see,
//! declared 1 px or smaller in either dimension or hidden by its own
//! `style`. Trackers are removed whatever the remote-content policy is, and
//! each is counted once; known ones are also named by vendor.

use crate::document::escape_html;
use crate::remote::{css_is_inert, css_is_remote};
use crate::sanitize::BlockedTracker;
use crate::sanitize::RemoteContent;
use crate::trackers::css::neutralize_css;
use crate::trackers::list::host_of;
use crate::trackers::TrackerList;
use crate::url::{is_remote_url, normalize, percent_decode};

/// What the remote-image pass found in a message body.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(crate) struct RemoteImages {
    /// Remote images that are shown once remote content is allowed.
    pub images: u32,
    /// Trackers removed from the body: known ones and tracking pixels.
    pub trackers: u32,
    /// Each distinct (vendor, host) of the removed trackers, in order of
    /// first appearance; pixel-rule trackers have no vendor.
    pub blocked: Vec<BlockedTracker>,
    /// A remote `background` attribute or remote CSS in a `style` attribute
    /// is left after the trackers were removed.
    pub other_remote: bool,
}

impl RemoteImages {
    /// Count one removed tracker.
    ///
    /// Inputs: the vendor's display name (`None` for a pixel-rule tracker)
    /// and the tracker's URL. Adds one to the count, and the (vendor, host)
    /// pair to [`RemoteImages::blocked`] unless it is already there.
    fn tracker(&mut self, vendor: Option<&str>, url: &str) {
        self.trackers += 1;
        let host = host_of(url).unwrap_or_else(|| name_and_host(url).1);
        let seen = self.blocked.iter().any(|b| b.vendor.as_deref() == vendor && b.host == host);
        if !seen {
            self.blocked.push(BlockedTracker { vendor: vendor.map(str::to_string), host });
        }
    }
}

/// What stands for a remote image the policy blocks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum BlockedImages {
    /// Its placeholder.
    Replaced,
    /// Its placeholder with the image after it: for text that names images
    /// and is folded as it is shown.
    Kept,
}

/// Removes trackers from a sanitized body, counts remote images and, under
/// the blocking policy, replaces each remote image with a placeholder.
///
/// Inputs: the sanitizer's output, the remote-content policy, the list of
/// known trackers, and whether blocked images stay after their placeholders.
/// Known-tracker `<img>` tags and tracking pixels are dropped; known-tracker
/// `background` attributes are dropped; known-tracker URLs in `style`
/// attributes and `<style>` blocks are made inert. Under the blocking policy
/// every other remote image becomes a [`blocked_placeholder`]. Returns the new
/// body and what was found.
pub(crate) fn strip_trackers(
    body: &str,
    policy: RemoteContent,
    list: &TrackerList,
    blocked: BlockedImages,
) -> (String, RemoteImages) {
    let lower = body.to_ascii_lowercase();
    let mut out = String::with_capacity(body.len());
    let mut found = RemoteImages::default();
    let mut cursor = 0;
    while let Some(offset) = lower[cursor..].find('<') {
        let start = cursor + offset;
        out.push_str(&body[cursor..start]);
        if lower[start..].starts_with("<style") {
            // Raw text: copy the open tag, clean the CSS, stop at the closing tag.
            let open_end = tag_end(body, start);
            let end = lower[open_end..].find("</style").map_or(body.len(), |i| open_end + i);
            out.push_str(&body[start..open_end]);
            let (css, matches) = neutralize_css(&body[open_end..end], false, list);
            matches.into_iter().for_each(|(vendor, url)| found.tracker(Some(vendor), &url));
            out.push_str(&css);
            cursor = end;
            if cursor < body.len() {
                out.push('<');
                cursor += 1;
            }
            continue;
        }
        let end = tag_end(body, start);
        let tag = &body[start..end];
        let attributes = attributes_of(tag);
        let value = |name: &str| attributes.iter().find(|a| a.name == name).map(|a| a.value.as_str());
        if is_img_tag(&lower[start..end]) && value("src").is_some_and(is_remote_url) {
            let src = value("src").unwrap_or_default();
            if let Some(vendor) = list.vendor_for(src) {
                found.tracker(Some(vendor), src);
                cursor = end;
                continue;
            }
            if is_tracker(value("width"), value("height"), value("style")) {
                found.tracker(None, src);
                cursor = end;
                continue;
            }
            found.images += 1;
            match policy {
                RemoteContent::Block => {
                    found.other_remote |= value("style").is_some_and(css_is_remote);
                    out.push_str(&blocked_placeholder(src, value("alt"), value("width"), value("height")));
                    match blocked {
                        BlockedImages::Replaced => {}
                        BlockedImages::Kept => out.push_str(tag),
                    }
                    cursor = end;
                    continue;
                }
                RemoteContent::Allow => {}
            }
        }
        out.push_str(&clean_tag(tag, &attributes, list, &mut found));
        cursor = end;
    }
    out.push_str(&body[cursor..]);
    (out, found)
}

/// Whether a body's styles surely load nothing.
///
/// Input: the body after [`strip_trackers`]. Returns false when a `style`
/// attribute or a `<style>` element holds CSS that is not
/// [`css_is_inert`].
pub(crate) fn styles_are_inert(body: &str) -> bool {
    let lower = body.to_ascii_lowercase();
    let mut cursor = 0;
    while let Some(offset) = lower[cursor..].find('<') {
        let start = cursor + offset;
        let open_end = tag_end(body, start);
        if attributes_of(&body[start..open_end]).iter().any(|a| a.name == "style" && !css_is_inert(&a.value)) {
            return false;
        }
        cursor = open_end;
        if lower[start..].starts_with("<style") {
            cursor = lower[open_end..].find("</style").map_or(body.len(), |i| open_end + i);
            if !css_is_inert(&body[open_end..cursor]) {
                return false;
            }
        }
    }
    true
}

/// A start tag with its known-tracker references removed.
///
/// Inputs: the serialized tag, its attributes, the list, and the findings to
/// update. A `background` attribute naming a known tracker is dropped and
/// tracker URLs in the `style` attribute are made inert; each counts as one
/// tracker. A remote `background` or remote CSS that remains sets
/// [`RemoteImages::other_remote`]. Returns the tag text (unchanged when
/// nothing matched).
fn clean_tag(tag: &str, attributes: &[Attribute], list: &TrackerList, found: &mut RemoteImages) -> String {
    let mut out = String::with_capacity(tag.len());
    let mut cursor = 0;
    for attribute in attributes {
        match attribute.name.as_str() {
            "background" if is_remote_url(&attribute.value) => {
                if let Some(vendor) = list.vendor_for(&attribute.value) {
                    found.tracker(Some(vendor), &attribute.value);
                    out.push_str(&tag[cursor..attribute.span.0]);
                    cursor = attribute.span.1;
                } else {
                    found.other_remote = true;
                }
            }
            "style" => {
                let (raw_start, raw_end) = attribute.raw_value;
                let (css, matches) = neutralize_css(&tag[raw_start..raw_end], true, list);
                found.other_remote |= css_is_remote(&css);
                if !matches.is_empty() {
                    matches.into_iter().for_each(|(vendor, url)| found.tracker(Some(vendor), &url));
                    out.push_str(&tag[cursor..raw_start]);
                    out.push_str(&css);
                    cursor = raw_end;
                }
            }
            // Attribute names are an open set: the others hold no remote reference.
            _ => {}
        }
    }
    out.push_str(&tag[cursor..]);
    out
}

/// The folded "image" icon of the design, drawn inline; colours come from the
/// base stylesheet (`.rimu-blocked`).
const BLOCKED_ICON: &str = "<svg width=\"20\" height=\"20\" viewBox=\"0 0 16 16\" aria-hidden=\"true\">\
<path class=\"f\" transform=\"translate(1.5 7.5)\" d=\"M0 4L4 0L7 3L9 1L13 4.5L13 6L0 6Z\"/>\
<path class=\"l\" transform=\"translate(1.5 2.5)\" d=\"M0 9L4 5L7 8L9 6L13 9.5M0 0L13 0L13 11L0 11ZM9 1.5L10.3 2.8L9 4.1L7.7 2.8Z\"/></svg>";

/// What the name of a picture ends in.
const PICTURE_EXTENSIONS: &[&str] =
    &["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic", "heif", "avif", "ico"];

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
    format!("<div class=\"rimu-blocked\"{size}><div>{icon}{caption}</div></div>")
}

/// The length of the blocked-image placeholder that `html` starts with.
///
/// Input: serialized HTML. Returns the byte length of the placeholder when
/// `html` starts with exactly what [`blocked_placeholder`] writes (its box
/// with one of the two size styles, then the optional icon and the optional
/// caption of plain text), else `None`. A mail cannot pass for one by
/// writing the class itself: any other style or content does not match.
pub(crate) fn placeholder_at(html: &str) -> Option<usize> {
    let rest = html.strip_prefix("<div class=\"rimu-blocked\" style=\"")?;
    let (style, rest) = rest.split_once('"')?;
    let sized = || {
        let (width, height) = style.strip_prefix("width:")?.split_once("px;height:")?;
        let height = height.strip_suffix("px")?;
        let digits = |text: &str| !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
        (digits(width) && digits(height)).then_some(())
    };
    if style != "min-width:48px" && sized().is_none() {
        return None;
    }
    let rest = rest.strip_prefix("><div>")?;
    let rest = rest.strip_prefix(BLOCKED_ICON).unwrap_or(rest);
    let rest = match rest.strip_prefix("<span>") {
        Some(caption) => {
            let (text, after) = caption.split_once("</span>")?;
            if text.contains('<') {
                return None;
            }
            after
        }
        None => rest,
    };
    let rest = rest.strip_prefix("</div></div>")?;
    Some(html.len() - rest.len())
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

/// The file name in the address of a picture on the web.
///
/// Input: the address. Returns its last part, percent-decoded, when that ends
/// like the name of a picture; any other says nothing to a reader.
pub(crate) fn file_name_in(src: &str) -> Option<String> {
    let name = String::from_utf8_lossy(&percent_decode(&name_and_host(src).0)).into_owned();
    let (stem, extension) = name.rsplit_once('.')?;
    let known = PICTURE_EXTENSIONS.contains(&extension.to_ascii_lowercase().as_str());
    (known && !stem.is_empty() && !name.contains(['/', '\\'])).then_some(name)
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
pub(crate) fn tag_end(body: &str, start: usize) -> usize {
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

/// One attribute of a serialized start tag.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Attribute {
    /// Lower-case name.
    pub(crate) name: String,
    /// Unescaped value; empty for an attribute without one.
    pub(crate) value: String,
    /// Byte range of the whole attribute in the tag, from the whitespace
    /// before its name to the end of its value.
    span: (usize, usize),
    /// Byte range of the value as written (still escaped, without quotes).
    raw_value: (usize, usize),
}

/// The attributes of a serialized start tag.
///
/// Input: the whole tag, `<name a="b" c>`. Returns each attribute with its
/// lower-case name, unescaped value (empty when it has none) and positions.
pub(crate) fn attributes_of(tag: &str) -> Vec<Attribute> {
    let inner_end = tag.strip_suffix('>').map_or(tag.len(), str::len);
    let inner_end = tag[..inner_end].strip_suffix('/').map_or(inner_end, str::len);
    let mut pos = tag.find(|c: char| c.is_ascii_whitespace()).unwrap_or(inner_end).min(inner_end);
    let mut attributes = Vec::new();
    loop {
        let span_start = pos;
        pos += tag[pos..inner_end].len() - tag[pos..inner_end].trim_start().len();
        if pos >= inner_end {
            return attributes;
        }
        let rest = &tag[pos..inner_end];
        let name_end = rest.find(|c: char| c == '=' || c.is_ascii_whitespace()).unwrap_or(rest.len());
        let name = rest[..name_end].to_ascii_lowercase();
        pos += name_end;
        let mut raw_value = (pos, pos);
        if tag[pos..inner_end].starts_with("=\"") {
            let value_start = pos + 2;
            let close = tag[value_start..inner_end].find('"').map_or(inner_end, |i| value_start + i);
            raw_value = (value_start, close);
            pos = (close + 1).min(inner_end);
        } else if tag[pos..inner_end].starts_with('=') {
            let value_start = pos + 1;
            let close = tag[value_start..inner_end]
                .find(|c: char| c.is_ascii_whitespace())
                .map_or(inner_end, |i| value_start + i);
            raw_value = (value_start, close);
            pos = close;
        }
        if name.is_empty() {
            // A stray `=` or quote: step over it so the scan always advances.
            pos = (pos + 1).min(inner_end);
            continue;
        }
        let value = unescape(&tag[raw_value.0..raw_value.1]);
        attributes.push(Attribute { name, value, span: (span_start, pos), raw_value });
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
        let tag = "<img src=\"https://x/a?b=1&amp;c=2\" alt=\"a &gt; b\" hidden width=\"1\">";
        let attributes = attributes_of(tag);
        let pairs: Vec<(&str, &str)> = attributes.iter().map(|a| (a.name.as_str(), a.value.as_str())).collect();
        assert_eq!(pairs, [("src", "https://x/a?b=1&c=2"), ("alt", "a > b"), ("hidden", ""), ("width", "1")]);
        assert_eq!(&tag[attributes[1].span.0..attributes[1].span.1], " alt=\"a &gt; b\"");
        assert_eq!(&tag[attributes[0].raw_value.0..attributes[0].raw_value.1], "https://x/a?b=1&amp;c=2");
        assert_eq!(&tag[attributes[2].span.0..attributes[2].span.1], " hidden");
        let closed = attributes_of("<br/>");
        assert!(closed.is_empty(), "{closed:?}");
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
        let (out, found) = strip_trackers(body, RemoteContent::Block, &TrackerList::default(), BlockedImages::Replaced);
        assert_eq!(out, body);
        assert_eq!(found, RemoteImages::default());
    }
}
