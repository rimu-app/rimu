//! Conservative detection of remote (network) references in mail HTML.
//!
//! Nothing here parses CSS. The Content-Security-Policy in the wrapper document
//! is what actually blocks loads; this module only drives the "remote content
//! blocked" notice, so it errs towards reporting.
//!
//! Known limits: CSS escape sequences (`\75 rl(http://...)`) are not decoded, so
//! such a payload is blocked by the CSP but may not be reported. Remote
//! stylesheets via `<link>` are stripped by the sanitizer and not reported.

use crate::url::{is_remote_url, normalize};

/// Returns true when a CSS fragment (a `style` attribute value or the text of
/// a `<style>` element) may reference a remote resource.
///
/// Reports `@import`, any `http:`/`https:` text, and `url(` followed by a
/// protocol-relative `//` address (quotes and whitespace skipped). Matching is
/// case-insensitive.
pub(crate) fn css_is_remote(css: &str) -> bool {
    let lower = css.to_ascii_lowercase();
    if lower.contains("@import") || lower.contains("http:") || lower.contains("https:") {
        return true;
    }
    let mut rest = lower.as_str();
    while let Some(pos) = rest.find("url(") {
        rest = &rest[pos + 4..];
        let arg = rest.trim_start_matches(|c: char| c.is_whitespace() || c == '"' || c == '\'');
        if arg.starts_with("//") {
            return true;
        }
    }
    false
}

/// Returns true when a CSS fragment surely loads nothing, whatever the
/// Content-Security-Policy allows.
///
/// Unlike [`css_is_remote`] this errs towards "may load": a backslash can
/// spell `url(` or an address in a way the other check does not see, and
/// `//` starts an address without naming a scheme.
pub(crate) fn css_is_inert(css: &str) -> bool {
    !css.contains('\\') && !css.contains("//") && !css_is_remote(css)
}

/// Returns true when a `srcset` value lists any non-embedded candidate.
///
/// Inputs: the raw attribute value. Any candidate that is not a `data:` or
/// `cid:` URL counts, so the check is conservative.
pub(crate) fn srcset_is_remote(srcset: &str) -> bool {
    srcset
        .split(',')
        .filter_map(|candidate| candidate.split_whitespace().next())
        .any(|url| is_remote_url(url) || normalize(url).starts_with("//"))
}

/// Returns true when any `<style>` element in `html` has remote CSS.
///
/// `html` must be serializer output (the sanitized fragment), where a `<style>`
/// element's text is raw and ends at the first `</style`.
pub(crate) fn style_blocks_remote(html: &str) -> bool {
    let lower = html.to_ascii_lowercase();
    let mut cursor = 0;
    while let Some(start) = lower[cursor..].find("<style") {
        let tag_start = cursor + start;
        let Some(open_end) = lower[tag_start..].find('>') else {
            return false;
        };
        let body_start = tag_start + open_end + 1;
        let body_end = lower[body_start..].find("</style").map_or(lower.len(), |i| body_start + i);
        if css_is_remote(&html[body_start..body_end]) {
            return true;
        }
        cursor = body_end;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn css_detection() {
        assert!(css_is_remote("background:URL( 'https://x/y.png')"));
        assert!(css_is_remote("background:url(//x/y.png)"));
        assert!(css_is_remote("@import 'a.css';"));
        assert!(!css_is_remote("background:url(data:image/png;base64,AAA)"));
        assert!(!css_is_remote("color:red"));
    }

    #[test]
    fn inert_css() {
        assert!(css_is_inert("color:red;background:url(data:image/png;base64,AAA)"));
        for css in ["background:\\75 rl(x)", "background:image-set(\"//x/y.png\" 1x)", "@import 'a.css'"] {
            assert!(!css_is_inert(css), "{css}");
        }
    }

    #[test]
    fn srcset_detection() {
        assert!(srcset_is_remote("a.png 1x, https://x/b.png 2x"));
        assert!(!srcset_is_remote("data:image/png;base64,AAA 1x, cid:x 2x"));
    }

    #[test]
    fn style_block_scan() {
        assert!(style_blocks_remote("<p>a</p><style>p{background:url(http://x)}</style>"));
        assert!(!style_blocks_remote("<style>p{color:red}</style><p>http://x</p>"));
    }
}
