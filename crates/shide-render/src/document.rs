//! Document wrapper and Content-Security-Policy text.
//!
//! The CSP is the enforcement layer for everything the sanitizer does not
//! parse (CSS `url()`, `@import`, fonts). Decision: images are the only
//! network resource ever allowed, and only under [`RemoteContent::Allow`]. No
//! `script-src` is granted, so `default-src 'none'` also blocks scripts, frames,
//! forms targets, fonts, media and connections. The `Allow` policy lists both
//! `https:` and `http:` for images; the message is not upgraded.

use crate::sanitize::RemoteContent;

/// Base stylesheet of every rendered document.
///
/// Emitted inside `<style id="shide-base">` before the message's own styles,
/// so message CSS overrides it. It gives unstyled mail the system font and
/// comfortable margins, follows the light or dark appearance for mail that
/// sets no colours of its own, keeps wide images inside the pane, and styles
/// the placeholder of a blocked image (`.shide-blocked`; the design's
/// bg/inset, border/strong, text/tertiary and icon colours for both
/// appearances).
pub const BASE_STYLE: &str = "\
:root{color-scheme:light dark}\
html,body{background:transparent}\
body{font:15px/1.5 -apple-system,system-ui,sans-serif;margin:16px 20px;overflow-wrap:anywhere}\
img{max-width:100%;height:auto}\
pre,code{font:13px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}\
blockquote{margin:0 0 0 12px;padding-left:12px;border-left:2px solid color-mix(in srgb,currentColor 25%,transparent)}\
.shide-blocked{display:inline-block;position:relative;box-sizing:border-box;width:100%;height:48px;\
max-width:100%;overflow:hidden;vertical-align:top;\
border:1px dashed #bfccd8;border-radius:6px;background:#e4ebf1;color:#8294a3;\
font:11px/14px -apple-system,system-ui,sans-serif;text-align:center}\
.shide-blocked>div{position:absolute;top:0;right:0;bottom:0;left:0;display:flex;flex-direction:column;\
align-items:center;justify-content:center;gap:6px;overflow:hidden}\
.shide-blocked span{max-width:100%;box-sizing:border-box;padding:0 8px;overflow:hidden;\
text-overflow:ellipsis;white-space:nowrap}\
.shide-blocked svg{flex:none}\
.shide-blocked .f{fill:#bbdae9}\
.shide-blocked .l{fill:none;stroke:#4d6071;stroke-width:1.25}\
@media (prefers-color-scheme:dark){\
.shide-blocked{border-color:#34424f;background:#1c2631;color:#627587}\
.shide-blocked .f{fill:#24485d}\
.shide-blocked .l{stroke:#9dafbf}}";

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

/// Wraps an already-safe body fragment in a complete HTML document.
///
/// The head holds `<meta charset>`, the CSP `<meta http-equiv>` (first, before
/// any content) and the base style placeholder. `body` is inserted verbatim and
/// must already be sanitized or escaped. `csp` must not contain `"`.
pub(crate) fn wrap_document(body: &str, csp: &str) -> String {
    format!(
        "<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n\
         <meta http-equiv=\"Content-Security-Policy\" content=\"{csp}\">\n\
         <style id=\"shide-base\">{BASE_STYLE}</style>\n</head>\n<body>\n{body}\n</body>\n</html>\n"
    )
}

/// Escapes `&`, `<`, `>`, `"` and `'` for use in HTML text or attributes.
pub(crate) fn escape_html(text: &str) -> String {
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
    let body = format!(
        "<div class=\"shide-plain\" style=\"white-space: pre-wrap; overflow-wrap: anywhere;\">{}</div>",
        escape_html(text)
    );
    wrap_document(&body, CSP_BLOCK)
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
    fn csp_text_matches_architecture() {
        assert_eq!(
            csp_for(RemoteContent::Block),
            "default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid:"
        );
        assert!(csp_for(RemoteContent::Allow).ends_with("img-src data: shide-cid: https: http:"));
    }
}
