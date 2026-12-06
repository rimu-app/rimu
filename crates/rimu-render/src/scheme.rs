//! How an HTML mail relates to light and dark appearance.
//!
//! Mail is written for a white page unless it says otherwise. The app shows
//! such mail on a light "paper" card when the app itself is dark; mail that
//! declares dark support, and mail that sets no colours at all (plain
//! Markdown-authored mail), follows the app's appearance instead.

/// How a rendered HTML body should be shown in a dark app.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ColorSupport {
    /// The mail declares dark support: render it with the dark colour scheme.
    DeclaresDark,
    /// The mail sets no colours of its own: it follows the app's appearance.
    Unstyled,
    /// The mail styles itself for a light page: show it on light paper.
    LightOnly,
}

/// Classify an HTML mail.
///
/// Inputs: the raw HTML as received (a `color-scheme` meta tag is read here,
/// before the sanitizer removes it) and the sanitized body. Dark support
/// means a `color-scheme` meta tag or CSS property that includes `dark`, or
/// any `prefers-color-scheme: dark` rule.
pub(crate) fn color_support(raw_html: &str, sanitized_body: &str) -> ColorSupport {
    if declares_dark(raw_html) {
        ColorSupport::DeclaresDark
    } else if sets_colors(sanitized_body) {
        ColorSupport::LightOnly
    } else {
        ColorSupport::Unstyled
    }
}

/// Whether the HTML says it supports a dark colour scheme.
fn declares_dark(html: &str) -> bool {
    let compact: String = html.to_ascii_lowercase().chars().filter(|c| !c.is_whitespace()).collect();
    if compact.contains("prefers-color-scheme:dark") {
        return true;
    }
    // `color-scheme` as a meta name or a CSS property, with `dark` in its value.
    let mut rest = compact.as_str();
    while let Some(found) = rest.find("color-scheme") {
        let before = &rest[..found];
        let after = &rest[found + "color-scheme".len()..];
        rest = after;
        if before.ends_with("prefers-") || before.ends_with("supported-") {
            continue;
        }
        let mut value_end = after.find([';', '}', '>']).unwrap_or(after.len()).min(60);
        while !after.is_char_boundary(value_end) {
            value_end -= 1;
        }
        if after[..value_end].contains("dark") {
            return true;
        }
    }
    false
}

/// Whether the sanitized body sets any colour or background of its own.
fn sets_colors(body: &str) -> bool {
    let lower = body.to_ascii_lowercase();
    ["<style", "bgcolor=", "<font", "background", "color:", " color="].iter().any(|marker| lower.contains(marker))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dark_support_is_read_from_meta_property_and_media_rules() {
        for html in [
            "<meta name=\"color-scheme\" content=\"light dark\"><p>x</p>",
            "<style>:root { color-scheme: light dark; }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark) { p { color: #fff } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme:DARK){p{color:#fff}}</style>",
        ] {
            assert_eq!(color_support(html, html), ColorSupport::DeclaresDark, "{html}");
        }
        for html in [
            "<meta name=\"color-scheme\" content=\"light\"><p style=\"color:#000\">x</p>",
            "<style>:root{color-scheme:light only}</style><p>x</p>",
            "<style>@media (prefers-color-scheme: light) { p { color: #000 } }</style>",
            "<table bgcolor=\"#ffffff\"><tr><td>x</td></tr></table>",
            "<p><font color=\"red\">x</font></p>",
            "<div style=\"background:#fff\">x</div>",
        ] {
            assert_eq!(color_support(html, html), ColorSupport::LightOnly, "{html}");
        }
    }

    #[test]
    fn a_long_multibyte_value_is_cut_on_a_character_boundary() {
        let html = format!("<meta name=\"color-scheme\" content=\"{}", "é".repeat(40));
        assert!(!declares_dark(&html));
        let dark = format!("<meta name=\"color-scheme\" content=\"dark {}", "é".repeat(40));
        assert!(declares_dark(&dark));
    }

    #[test]
    fn mail_without_colours_follows_the_app() {
        let html = "<p>Yes, <strong>pizza</strong>.<br>See you.</p><ul><li>one</li></ul>";
        assert_eq!(color_support(html, html), ColorSupport::Unstyled);
    }
}
