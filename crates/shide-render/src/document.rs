//! Document wrapper and Content-Security-Policy text.
//!
//! The CSP is the enforcement layer for everything the sanitizer does not
//! parse (CSS `url()`, `@import`, fonts). Decision: images are the only
//! network resource ever allowed, and only under [`RemoteContent::Allow`]. No
//! `script-src` is granted, so `default-src 'none'` also blocks scripts, frames,
//! forms targets, fonts, media and connections. The `Allow` policy lists both
//! `https:` and `http:` for images; the message is not upgraded.

use crate::matches::{mark_plain_text, MatchFinder};
use crate::sanitize::RemoteContent;

/// Base stylesheet of every rendered document.
///
/// Emitted inside `<style id="shide-base">` before the message's own styles,
/// so message CSS overrides it. It gives unstyled mail the system font and
/// comfortable margins, follows the light or dark appearance for mail that
/// sets no colours of its own, keeps wide images inside the pane, and styles
/// the placeholder of a blocked image (`.shide-blocked`; the design's
/// bg/inset, border/strong, text/tertiary and icon colours for both
/// appearances). Each of those colours reads a `--shide-*` custom property
/// (`border-strong`, `bg-inset`, `text-tertiary`, `icon-facet`,
/// `text-secondary`) with today's value as fallback, and `.shide-text` reads
/// `--shide-text-primary`. A search match (`mark.shide-match`) gets the
/// design's highlight/match background (`--shide-highlight-match`), 2px past
/// the word on each side, radius 3, and keeps the text's own colour and
/// weight. The app may define the properties in a `<style>` it inserts
/// before `</head>`.
pub const BASE_STYLE: &str = "\
:root{color-scheme:light dark}\
html,body{background:transparent}\
body{font:15px/1.5 -apple-system,system-ui,sans-serif;margin:16px 20px;overflow-wrap:anywhere}\
img{max-width:100%;height:auto}\
pre,code{font:13px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}\
blockquote{margin:0 0 0 12px;padding-left:12px;border-left:2px solid color-mix(in srgb,currentColor 25%,transparent)}\
.shide-blocked{display:inline-block;position:relative;box-sizing:border-box;width:100%;height:48px;\
max-width:100%;overflow:hidden;vertical-align:top;\
border:1px dashed var(--shide-border-strong,#bfccd8);border-radius:6px;background:var(--shide-bg-inset,#e4ebf1);\
color:var(--shide-text-tertiary,#8294a3);\
font:11px/14px -apple-system,system-ui,sans-serif;text-align:center}\
.shide-blocked>div{position:absolute;top:0;right:0;bottom:0;left:0;display:flex;flex-direction:column;\
align-items:center;justify-content:center;gap:6px;overflow:hidden}\
.shide-blocked span{max-width:100%;box-sizing:border-box;padding:0 8px;overflow:hidden;\
text-overflow:ellipsis;white-space:nowrap}\
.shide-blocked svg{flex:none}\
.shide-blocked .f{fill:var(--shide-icon-facet,#bbdae9)}\
.shide-blocked .l{fill:none;stroke:var(--shide-text-secondary,#4d6071);stroke-width:1.25}\
.shide-text{color:var(--shide-text-primary,CanvasText)}\
mark.shide-match{background:var(--shide-highlight-match,#c5ecdd);color:inherit;padding:0 2px;border-radius:3px}\
@media (prefers-color-scheme:dark){\
mark.shide-match{background:var(--shide-highlight-match,#1e4a42)}\
.shide-blocked{border-color:var(--shide-border-strong,#34424f);background:var(--shide-bg-inset,#1c2631);\
color:var(--shide-text-tertiary,#627587)}\
.shide-blocked .f{fill:var(--shide-icon-facet,#24485d)}\
.shide-blocked .l{stroke:var(--shide-text-secondary,#9dafbf)}}";

/// CSP used when remote content is blocked (also the preview and plain text).
pub const CSP_BLOCK: &str = "default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid:";

/// CSP used when the user has allowed remote content: images only.
pub const CSP_ALLOW: &str = "default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid: https: http:";

/// Returns the CSP text for a remote-content policy.
///
/// Input: the policy. Output: the `content` value for the CSP `<meta>` tag.
pub fn csp_for(policy: RemoteContent) -> &'static str {
    match policy {
        RemoteContent::Block => CSP_BLOCK,
        RemoteContent::Allow => CSP_ALLOW,
    }
}

/// Who decides the colour of a document's body text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum BodyText {
    /// The app themes the text: `<body class="shide-text">`, coloured by `--shide-text-primary`.
    Themed,
    /// The message's own styles decide: a bare `<body>`.
    Own,
}

/// Wraps an already-safe body fragment in a complete HTML document.
///
/// The head holds `<meta charset>`, the CSP `<meta http-equiv>` (first, before
/// any content) and the base style placeholder. `body` is inserted verbatim and
/// must already be sanitized or escaped. `csp` must not contain `"`. `text`
/// picks `<body class="shide-text">` ([`BodyText::Themed`]) or `<body>`
/// ([`BodyText::Own`]). Returns the document.
pub(crate) fn wrap_document(body: &str, csp: &str, text: BodyText) -> String {
    let body_tag = match text {
        BodyText::Themed => "<body class=\"shide-text\">",
        BodyText::Own => "<body>",
    };
    format!(
        "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n\
         <meta http-equiv=\"Content-Security-Policy\" content=\"{csp}\">\n\
         <style id=\"shide-base\">{BASE_STYLE}</style>\n</head>\n{body_tag}\n{body}\n</body>\n</html>\n"
    )
}

/// Escapes `&`, `<`, `>`, `"` and `'` for use in HTML text or attributes.
///
/// Input: any text. Returns it with those five characters as character references.
pub fn escape_html(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            other => out.push(other),
        }
    }
    out
}

/// Renders a plain-text mail body as a safe HTML document.
///
/// The text is escaped and shown with `white-space: pre-wrap` under the Block
/// CSP. Bare URLs stay text. Input: the decoded body. Output: the document.
pub fn render_plain_text(text: &str) -> String {
    render_plain_text_marked(text, None)
}

/// [`render_plain_text`] with search matches marked.
///
/// Inputs: the decoded body and the finder that says which parts of it
/// matched the search (`None` marks nothing). Each match is wrapped in
/// `<mark class="shide-match">`. Output: the document.
pub fn render_plain_text_marked(text: &str, matches: Option<&MatchFinder<'_>>) -> String {
    let escaped = match matches {
        Some(find) => mark_plain_text(text, find),
        None => escape_html(text),
    };
    let body =
        format!("<div class=\"shide-plain\" style=\"white-space: pre-wrap; overflow-wrap: anywhere;\">{escaped}</div>");
    wrap_document(&body, CSP_BLOCK, BodyText::Themed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_text_is_escaped_and_pre_wrapped() {
        let doc = render_plain_text("a <script>x</script> & \"q\"\nhttp://x");
        assert!(doc.contains("&lt;script&gt;x&lt;/script&gt; &amp; &quot;q&quot;\nhttp://x"));
        assert!(!doc.contains("<script>"));
        assert!(doc.contains("pre-wrap"));
        assert!(doc.contains(CSP_BLOCK));
    }

    #[test]
    fn base_style_reads_custom_properties_with_todays_colours() {
        let (base, dark) = BASE_STYLE.split_once("@media (prefers-color-scheme:dark){").expect("dark block");
        for (needle, fallback_light, fallback_dark) in [
            ("border:1px dashed var(--shide-border-strong,", "#bfccd8", ""),
            ("background:var(--shide-bg-inset,", "#e4ebf1", ""),
            ("color:var(--shide-text-tertiary,", "#8294a3", ""),
            ("fill:var(--shide-icon-facet,", "#bbdae9", ""),
            ("stroke:var(--shide-text-secondary,", "#4d6071", ""),
            ("border-color:var(--shide-border-strong,", "", "#34424f"),
            ("background:var(--shide-bg-inset,", "", "#1c2631"),
            ("color:var(--shide-text-tertiary,", "", "#627587"),
            ("fill:var(--shide-icon-facet,", "", "#24485d"),
            ("stroke:var(--shide-text-secondary,", "", "#9dafbf"),
        ] {
            let (block, fallback) =
                if fallback_dark.is_empty() { (base, fallback_light) } else { (dark, fallback_dark) };
            assert!(block.contains(&format!("{needle}{fallback})")), "{needle}{fallback}");
        }
        assert!(BASE_STYLE.contains(".shide-text{color:var(--shide-text-primary,CanvasText)}"));
    }

    #[test]
    fn plain_text_matches_are_marked_and_styled() {
        let find = |text: &str| text.match_indices("q").map(|(i, _)| i..i + 1).collect::<Vec<_>>();
        let doc = render_plain_text_marked("a <q> & q", Some(&find));
        assert!(doc.contains(
            "a &lt;<mark class=\"shide-match\">q</mark>&gt; &amp; <mark class=\"shide-match\">q</mark></div>"
        ));
        assert_eq!(render_plain_text_marked("a <q>", None), render_plain_text("a <q>"));
        let (base, dark) = BASE_STYLE.split_once("@media (prefers-color-scheme:dark){").expect("dark block");
        assert!(base.contains(
            "mark.shide-match{background:var(--shide-highlight-match,#c5ecdd);color:inherit;padding:0 2px;border-radius:3px}"
        ));
        assert!(dark.contains("mark.shide-match{background:var(--shide-highlight-match,#1e4a42)}"));
    }

    #[test]
    fn plain_text_body_is_themed() {
        assert!(render_plain_text("x").contains("<body class=\"shide-text\">"));
    }

    #[test]
    fn wrap_document_body_class_follows_body_text() {
        assert!(wrap_document("x", CSP_BLOCK, BodyText::Themed).contains("<body class=\"shide-text\">\n"));
        assert!(wrap_document("x", CSP_BLOCK, BodyText::Own).contains("<body>\n"));
    }

    #[test]
    fn csp_comes_before_any_style() {
        let doc = render_plain_text("x");
        assert!(doc.find("Content-Security-Policy").unwrap() < doc.find("<style").unwrap());
    }

    #[test]
    fn csp_text_matches_architecture() {
        assert_eq!(
            csp_for(RemoteContent::Block),
            "default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid:"
        );
        assert!(csp_for(RemoteContent::Allow).ends_with("img-src data: shide-cid: https: http:"));
    }
}
