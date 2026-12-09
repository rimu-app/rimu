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
/// a `prefers-color-scheme: dark` rule that gives something a dark
/// background. A dark rule that only swaps a picture (shows a light logo,
/// hides the dark one) or recolours links, buttons or borders leaves the
/// mail's light page and dark text as they are, so such mail is still
/// light-only and the app darkens it like any other.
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
    if dark_media_rule_sets_dark_background(&compact) {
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

/// Whether a `prefers-color-scheme: dark` media rule of the HTML gives
/// something a dark background.
///
/// Input: the HTML in lower case with all whitespace removed. Returns `true`
/// when the block of at least one such rule (up to its matching closing
/// brace, or the end of the text when it is not closed) has a `background`
/// or `background-color` declaration whose value is dark (see
/// [`is_dark_background`]). A rule that only changes text, link or border
/// colours, keeps a brand colour on a button or swaps a picture does not
/// count: the page behind stays as light as the mail made it.
fn dark_media_rule_sets_dark_background(compact: &str) -> bool {
    const MARKER: &str = "prefers-color-scheme:dark";
    let mut rest = compact;
    while let Some(found) = rest.find(MARKER) {
        let after = &rest[found + MARKER.len()..];
        rest = after;
        let Some(open) = after.find('{') else {
            continue;
        };
        let mut depth: usize = 0;
        let mut end = after.len();
        for (index, byte) in after.bytes().enumerate().skip(open) {
            if byte == b'{' {
                depth += 1;
            } else if byte == b'}' {
                depth -= 1;
                if depth == 0 {
                    end = index;
                    break;
                }
            }
        }
        let mut block = &after[open..end];
        while let Some(at) = block.find("background") {
            let tail = &block[at + "background".len()..];
            block = tail;
            let Some(value) = tail.strip_prefix("-color:").or_else(|| tail.strip_prefix(':')) else {
                continue;
            };
            let value_end = value.find([';', '}']).unwrap_or(value.len());
            if is_dark_background(&value[..value_end]) {
                return true;
            }
        }
    }
    false
}

/// Whether a `background` value (lower case, no whitespace) paints a dark
/// surface.
///
/// A hex or `rgb()` colour is dark when none of its channels is above 110
/// (a saturated brand colour is not a dark surface); `black` is dark. `transparent`, `none`, `inherit`,
/// `initial`, `unset` and `white` are not. Anything else (a variable, a
/// gradient, a picture, another colour name) cannot be judged here and counts
/// as dark, so such mail keeps being trusted with its own dark version.
fn is_dark_background(value: &str) -> bool {
    let value = value.trim_end_matches("!important");
    /// Whether sRGB bytes are a dark surface: no channel above 110, so a
    /// saturated brand colour (a red button) is not one.
    fn is_dark(rgb: [f64; 3]) -> bool {
        rgb.iter().all(|channel| *channel <= 110.0)
    }
    if let Some(at) = value.find('#') {
        let hex: String = value[at + 1..].chars().take_while(char::is_ascii_hexdigit).collect();
        let digits: Vec<f64> = hex.chars().filter_map(|c| c.to_digit(16)).map(f64::from).collect();
        let rgb = match digits.len() {
            3 | 4 => [digits[0] * 17.0, digits[1] * 17.0, digits[2] * 17.0],
            6 | 8 => [digits[0] * 16.0 + digits[1], digits[2] * 16.0 + digits[3], digits[4] * 16.0 + digits[5]],
            _ => return true,
        };
        return is_dark(rgb);
    }
    if let Some(at) = value.find("rgb") {
        let numbers: Vec<f64> = value[at..]
            .split(|c: char| !c.is_ascii_digit() && c != '.')
            .filter(|part| !part.is_empty())
            .filter_map(|part| part.parse().ok())
            .collect();
        if numbers.len() >= 3 && !value[at..].contains('%') {
            return is_dark([numbers[0], numbers[1], numbers[2]]);
        }
        return true;
    }
    !matches!(value, "transparent" | "none" | "inherit" | "initial" | "unset" | "white" | "")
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
            "<style>@media (prefers-color-scheme: dark) { body { background: #111 } p { color: #fff } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme:DARK){td{background-color:rgb(20,20,24)!important}}</style>",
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
    fn a_dark_rule_without_a_dark_background_is_not_dark_support() {
        for html in [
            // Only a logo swap.
            "<style>@media (prefers-color-scheme: dark) { .dark-img { display:block !important; width:auto !important } \
             .light-img { display:none !important } }</style><table bgcolor=\"#ffffff\"><tr><td style=\"color:#333\">x</td></tr></table>",
            // Links, a border and a brand-coloured button, but the white page and its dark text stay.
            "<style>.body{color:#333}@media (prefers-color-scheme: dark) { .link { color:#ffffff !important } \
             .secondary { border:1px solid #FFFFFF !important } .primary { background-color:#db0011 !important } }</style>\
             <table bgcolor=\"#FFFFFF\"><tr><td class=\"body\">x</td></tr></table>",
            "<style>@media (prefers-color-scheme: dark) { p { color: #fff } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark) { td { background: #f3f3f3 } .a { background-color: transparent } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark)</style><p style=\"color:#333\">x</p>",
        ] {
            assert_eq!(color_support(html, html), ColorSupport::LightOnly, "{html}");
        }
        for html in [
            "<style>@media (prefers-color-scheme: dark) { .a { display:none } .b { background-color:#111 } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark) { .a { display:none } } \
             @media (prefers-color-scheme: dark) { body { background:#000 } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark) { body { background: black",
            "<style>@media (prefers-color-scheme: dark) { body { background: var(--page) } }</style><p>x</p>",
            "<style>@media (prefers-color-scheme: dark) { body { background: linear-gradient(#000, #111) } }</style><p>x</p>",
        ] {
            assert_eq!(color_support(html, html), ColorSupport::DeclaresDark, "{html}");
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
