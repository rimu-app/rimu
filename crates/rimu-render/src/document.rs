//! Document wrapper and Content-Security-Policy text.
//!
//! The CSP is the enforcement layer for everything the sanitizer does not
//! parse (CSS `url()`, `@import`, fonts). Decision: images are the only
//! network resource ever allowed, and only under [`RemoteContent::Allow`]. No
//! `script-src` is granted, so `default-src 'none'` also blocks scripts, frames,
//! forms targets, fonts, media and connections. The `Allow` policy lists both
//! `https:` and `http:` for images; the message is not upgraded.

use crate::matches::{mark_plain_text, MatchFinder};
use crate::quotes::{fold_plain, Quotes};
use crate::sanitize::RemoteContent;

/// Base stylesheet of every rendered document.
///
/// Emitted inside `<style id="rimu-base">` before the message's own styles,
/// so message CSS overrides it. It gives unstyled mail the system font and
/// comfortable margins, follows the light or dark appearance for mail that
/// sets no colours of its own, keeps wide images inside the pane, lets a
/// long word or link wrap where it would overflow its box
/// (`overflow-wrap:break-word`; not `anywhere`, which would also let a table
/// squeeze its columns narrower than their words and cut them mid-word), wraps
/// long preformatted lines, also inside a word (one would otherwise make the
/// app zoom the whole mail out to fit it; a table row with preformatted text
/// in several cells, such as line numbers beside code, keeps its words
/// whole), and styles
/// the placeholder of a blocked image (`.rimu-blocked`; the design's
/// bg/inset, border/strong, text/tertiary and icon colours for both
/// appearances). Each of those colours reads a `--rimu-*` custom property
/// (`border-strong`, `bg-inset`, `text-tertiary`, `icon-facet`,
/// `text-secondary`) with today's value as fallback, and `.rimu-text` reads
/// `--rimu-text-primary`. A search match (`mark.rimu-match`) gets the
/// design's highlight/match background (`--rimu-highlight-match`), 2px past
/// the word on each side, radius 3, and keeps the text's own colour and
/// weight. The button of a folded quote (`details[data-rimu-level]`, see
/// `crate::quotes`) is the design's pill: 30 by 16, radius 4, bg/inset,
/// three 3px dots in text/secondary, 14px from what is before and after the
/// quote and 16px above an open quote's text, and it is not printed. The
/// body's font and size read `--rimu-font` and `--rimu-font-size` (the
/// reader's choice; the system font at 15px without them), so they reach
/// mail that sets no font of its own; `pre` and `code` stay monospaced, 2px
/// smaller than the text. A simplified mail (`body.rimu-simple`, see
/// `crate::simplify`) has no margin at the sides, lines of at most 640px,
/// 12px between its blocks, links in the design's text/accent
/// (`--rimu-text-accent`), headings and text the sender set large
/// (`.rimu-h`) a third larger and semibold or as bold as the sender made
/// them (`.rimu-b`), and plain data tables whose cells wrap anywhere so a
/// table never runs wider than the text. The app may
/// define the properties in a `<style>` it inserts before `</head>`.
pub const BASE_STYLE: &str = "\
:root{color-scheme:light dark}\
html,body{background:transparent}\
body{font:var(--rimu-font-size,15px)/1.5 var(--rimu-font,-apple-system,system-ui,sans-serif);\
margin:16px 20px;overflow-wrap:break-word}\
img{max-width:100%;height:auto}\
pre,code{font:calc(var(--rimu-font-size,15px) - 2px)/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}\
pre{white-space:pre-wrap;overflow-wrap:anywhere}\
:where(tr:has(>:first-child pre):has(>:nth-child(n+2) pre)) pre{overflow-wrap:break-word}\
blockquote{margin:0 0 0 12px;padding-left:12px;border-left:2px solid color-mix(in srgb,currentColor 25%,transparent)}\
.rimu-blocked{display:inline-block;position:relative;box-sizing:border-box;width:100%;height:48px;\
max-width:100%;overflow:hidden;vertical-align:top;\
border:1px dashed var(--rimu-border-strong,#bfccd8);border-radius:6px;background:var(--rimu-bg-inset,#e4ebf1);\
color:var(--rimu-text-tertiary,#8294a3);\
font:11px/14px -apple-system,system-ui,sans-serif;text-align:center}\
.rimu-blocked>div{position:absolute;top:0;right:0;bottom:0;left:0;display:flex;flex-direction:column;\
align-items:center;justify-content:center;gap:6px;overflow:hidden}\
.rimu-blocked span{max-width:100%;box-sizing:border-box;padding:0 8px;overflow:hidden;\
text-overflow:ellipsis;white-space:nowrap}\
.rimu-blocked svg{flex:none}\
.rimu-blocked .f{fill:var(--rimu-icon-facet,#bbdae9)}\
.rimu-blocked .l{fill:none;stroke:var(--rimu-text-secondary,#4d6071);stroke-width:1.25}\
.rimu-text{color:var(--rimu-text-primary,CanvasText)}\
mark.rimu-match{background:var(--rimu-highlight-match,#c5ecdd);color:inherit;padding:0 2px;border-radius:3px}\
details[data-rimu-level]{margin:14px 0}\
details[data-rimu-level]>summary{display:flex;align-items:center;justify-content:center;gap:3px;\
box-sizing:border-box;width:30px;height:16px;margin:0;padding:0;border-radius:4px;\
background:var(--rimu-bg-inset,#e4ebf1);list-style:none;cursor:default;-webkit-user-select:none;user-select:none}\
details[data-rimu-level]>summary::-webkit-details-marker{display:none}\
details[data-rimu-level][open]>summary{margin-bottom:16px}\
details[data-rimu-level]>summary>span{width:3px;height:3px;border-radius:50%;\
background:var(--rimu-text-secondary,#4d6071)}\
@media print{details[data-rimu-level]>summary{display:none}}\
.rimu-simple{margin:4px 0;max-width:640px;line-height:1.4667}\
.rimu-simple a{color:var(--rimu-text-accent,#1b6a8f)}\
.rimu-simple p,.rimu-simple ul,.rimu-simple ol,.rimu-simple pre,.rimu-simple blockquote,.rimu-simple table,\
.rimu-simple .rimu-cell{margin-top:0;margin-bottom:12px}\
.rimu-simple h1,.rimu-simple h2,.rimu-simple h3,.rimu-simple h4,.rimu-simple h5,.rimu-simple h6{\
margin:0 0 12px;font-size:1em;font-weight:600}\
.rimu-simple h1,.rimu-simple h2,.rimu-simple .rimu-h{font-size:1.3333em;line-height:1.3}\
.rimu-simple .rimu-b{font-weight:600}\
.rimu-simple table{border-collapse:collapse}\
.rimu-simple td,.rimu-simple th{padding:3px 16px 3px 0;text-align:left;vertical-align:top}\
.rimu-simple th{font-weight:600}\
.rimu-simple>:last-child,.rimu-simple>:last-child>:last-child,\
.rimu-simple>:last-child>:last-child>:last-child{margin-bottom:0}\
@media (prefers-color-scheme:dark){\
.rimu-simple a{color:var(--rimu-text-accent,#7fcbea)}\
mark.rimu-match{background:var(--rimu-highlight-match,#1e4a42)}\
details[data-rimu-level]>summary{background:var(--rimu-bg-inset,#1c2631)}\
details[data-rimu-level]>summary>span{background:var(--rimu-text-secondary,#9dafbf)}\
.rimu-blocked{border-color:var(--rimu-border-strong,#34424f);background:var(--rimu-bg-inset,#1c2631);\
color:var(--rimu-text-tertiary,#627587)}\
.rimu-blocked .f{fill:var(--rimu-icon-facet,#24485d)}\
.rimu-blocked .l{stroke:var(--rimu-text-secondary,#9dafbf)}}";

/// CSP used when remote content is blocked (also the preview and plain text).
pub const CSP_BLOCK: &str = "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:";

/// CSP used when the user has allowed remote content: images only.
pub const CSP_ALLOW: &str = "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid: https: http:";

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
    /// The app themes the text: `<body class="rimu-text">`, coloured by `--rimu-text-primary`.
    Themed,
    /// The message's own styles decide: a bare `<body>`.
    Own,
    /// A simplified mail: themed text in the simplified style,
    /// `<body class="rimu-text rimu-simple">`.
    Simplified,
}

/// Wraps an already-safe body fragment in a complete HTML document.
///
/// The head holds `<meta charset>`, the CSP `<meta http-equiv>` (first, before
/// any content) and the base style placeholder. `body` is inserted verbatim and
/// must already be sanitized or escaped. `csp` must not contain `"`. `text`
/// picks `<body class="rimu-text">` ([`BodyText::Themed`]), `<body>`
/// ([`BodyText::Own`]) or `<body class="rimu-text rimu-simple">`
/// ([`BodyText::Simplified`]). Returns the document.
pub(crate) fn wrap_document(body: &str, csp: &str, text: BodyText) -> String {
    let body_tag = match text {
        BodyText::Themed => "<body class=\"rimu-text\">",
        BodyText::Own => "<body>",
        BodyText::Simplified => "<body class=\"rimu-text rimu-simple\">",
    };
    format!(
        "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n\
         <meta http-equiv=\"Content-Security-Policy\" content=\"{csp}\">\n\
         <style id=\"rimu-base\">{BASE_STYLE}</style>\n</head>\n{body_tag}\n{body}\n</body>\n</html>\n"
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
    render_plain_text_marked(text, None, Quotes::Keep)
}

/// [`render_plain_text`] with search matches marked.
///
/// Inputs: the decoded body, the finder that says which parts of it
/// matched the search (`None` marks nothing) and what to do with quoted
/// earlier messages. Each match is wrapped in `<mark class="rimu-match">`;
/// under [`Quotes::Fold`] the quoted lines at the end of the text are
/// wrapped in closed `<details class="rimu-quote">` elements (see
/// `crate::quotes`). Output: the document.
pub fn render_plain_text_marked(text: &str, matches: Option<&MatchFinder<'_>>, quotes: Quotes) -> String {
    let escaped = match (quotes, matches) {
        (Quotes::Fold { is_forward }, _) => fold_plain(text, matches, is_forward),
        (Quotes::Keep, Some(find)) => mark_plain_text(text, find),
        (Quotes::Keep, None) => escape_html(text),
    };
    let body =
        format!("<div class=\"rimu-plain\" style=\"white-space: pre-wrap; overflow-wrap: anywhere;\">{escaped}</div>");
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
            ("border:1px dashed var(--rimu-border-strong,", "#bfccd8", ""),
            ("background:var(--rimu-bg-inset,", "#e4ebf1", ""),
            ("color:var(--rimu-text-tertiary,", "#8294a3", ""),
            ("fill:var(--rimu-icon-facet,", "#bbdae9", ""),
            ("stroke:var(--rimu-text-secondary,", "#4d6071", ""),
            ("border-color:var(--rimu-border-strong,", "", "#34424f"),
            ("background:var(--rimu-bg-inset,", "", "#1c2631"),
            ("color:var(--rimu-text-tertiary,", "", "#627587"),
            ("fill:var(--rimu-icon-facet,", "", "#24485d"),
            ("stroke:var(--rimu-text-secondary,", "", "#9dafbf"),
        ] {
            let (block, fallback) =
                if fallback_dark.is_empty() { (base, fallback_light) } else { (dark, fallback_dark) };
            assert!(block.contains(&format!("{needle}{fallback})")), "{needle}{fallback}");
        }
        assert!(BASE_STYLE.contains(".rimu-text{color:var(--rimu-text-primary,CanvasText)}"));
    }

    #[test]
    fn body_wraps_long_words_without_shrinking_table_columns() {
        let body_rule =
            BASE_STYLE.split('}').find(|rule| rule.starts_with("body{")).expect("the base style has a body rule");
        assert!(body_rule.contains("overflow-wrap:break-word"), "{body_rule}");
        let anywhere = BASE_STYLE.split('}').filter(|rule| rule.contains("overflow-wrap:anywhere"));
        assert_eq!(anywhere.collect::<Vec<_>>(), ["pre{white-space:pre-wrap;overflow-wrap:anywhere"]);
        // The last block ends the body: no gap under it.
        assert!(BASE_STYLE.contains(".rimu-simple>:last-child>:last-child>:last-child{margin-bottom:0}"));
        // A table of figures keeps whole words; one too wide is zoomed out by the app.
        assert!(BASE_STYLE
            .contains(".rimu-simple td,.rimu-simple th{padding:3px 16px 3px 0;text-align:left;vertical-align:top}"));
        // Plain text has no tables, so its own wrapper may break anywhere.
        assert!(render_plain_text("x").contains("overflow-wrap: anywhere;"));
    }

    #[test]
    fn preformatted_text_wraps() {
        // One long line would otherwise make the app zoom the whole mail out.
        assert!(BASE_STYLE.contains("}pre{white-space:pre-wrap;overflow-wrap:anywhere}"));
    }

    #[test]
    fn plain_text_matches_are_marked_and_styled() {
        let find = |text: &str| text.match_indices("q").map(|(i, _)| i..i + 1).collect::<Vec<_>>();
        let doc = render_plain_text_marked("a <q> & q", Some(&find), Quotes::Keep);
        assert!(doc
            .contains("a &lt;<mark class=\"rimu-match\">q</mark>&gt; &amp; <mark class=\"rimu-match\">q</mark></div>"));
        assert_eq!(render_plain_text_marked("a <q>", None, Quotes::Keep), render_plain_text("a <q>"));
        let (base, dark) = BASE_STYLE.split_once("@media (prefers-color-scheme:dark){").expect("dark block");
        assert!(base.contains(
            "mark.rimu-match{background:var(--rimu-highlight-match,#c5ecdd);color:inherit;padding:0 2px;border-radius:3px}"
        ));
        assert!(dark.contains("mark.rimu-match{background:var(--rimu-highlight-match,#1e4a42)}"));
    }

    #[test]
    fn font_and_size_read_custom_properties_with_todays_values() {
        assert!(BASE_STYLE
            .contains("body{font:var(--rimu-font-size,15px)/1.5 var(--rimu-font,-apple-system,system-ui,sans-serif);"));
        assert!(BASE_STYLE.contains(
            "pre,code{font:calc(var(--rimu-font-size,15px) - 2px)/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}"
        ));
    }

    #[test]
    fn plain_text_body_is_themed() {
        assert!(render_plain_text("x").contains("<body class=\"rimu-text\">"));
    }

    #[test]
    fn wrap_document_body_class_follows_body_text() {
        assert!(wrap_document("x", CSP_BLOCK, BodyText::Themed).contains("<body class=\"rimu-text\">\n"));
        assert!(wrap_document("x", CSP_BLOCK, BodyText::Own).contains("<body>\n"));
        assert!(
            wrap_document("x", CSP_BLOCK, BodyText::Simplified).contains("<body class=\"rimu-text rimu-simple\">\n")
        );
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
            "default-src 'none'; style-src 'unsafe-inline'; img-src data: rimu-cid:"
        );
        assert!(csp_for(RemoteContent::Allow).ends_with("img-src data: rimu-cid: https: http:"));
    }
}
