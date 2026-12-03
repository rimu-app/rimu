//! Outgoing Markdown to email bodies.

use pulldown_cmark::{html, CowStr, Event, Options, Parser, Tag};

use crate::document::{wrap_document, BodyText, CSP_BLOCK};
use crate::url::{is_cid_url, is_data_image, scheme_of};

/// Both parts of an outgoing multipart/alternative message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmailBody {
    /// HTML fragment for the `text/html` part.
    pub html: String,
    /// Plain-text alternative: the Markdown source with `\n` line endings.
    pub text: String,
}

/// Parser extensions: tables, strikethrough, task lists and footnotes.
fn options() -> Options {
    Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS | Options::ENABLE_FOOTNOTES
}

/// Returns true when a Markdown destination may be emitted for a link or image.
///
/// Allowed: relative references, `http`, `https`, `mailto`, `cid`, and
/// `data:image/*` for images only.
fn destination_is_safe(dest: &str, is_image: bool) -> bool {
    match scheme_of(dest).as_deref() {
        None | Some("http") | Some("https") | Some("mailto") => true,
        Some("cid") => is_cid_url(dest),
        Some("data") => is_image && is_data_image(dest),
        Some(_) => false,
    }
}

/// Neutralizes one parser event and applies the mail-writing line rule.
///
/// A single line break inside a paragraph becomes a hard break (`<br>`), so
/// lines stay lines; a blank line still starts a new paragraph, and code
/// blocks are unaffected.
/// Raw HTML (block or inline) becomes plain text, which the writer escapes, so
/// it is shown literally rather than dropped. Links and images with an unsafe
/// scheme (for example `javascript:`) get an empty destination. Every other
/// event passes through untouched; this is a deliberate pass-through, not an
/// omitted case.
fn neutralize(event: Event<'_>) -> Event<'_> {
    if let Event::Html(raw) | Event::InlineHtml(raw) = event {
        return Event::Text(raw);
    }
    // One line break in the source is one line break in the mail, as people
    // write mail (CommonMark alone would join the lines into one).
    if let Event::SoftBreak = event {
        return Event::HardBreak;
    }
    if let Event::Start(Tag::Link { link_type, dest_url, title, id }) = event {
        let dest_url = if destination_is_safe(&dest_url, false) { dest_url } else { CowStr::from("") };
        return Event::Start(Tag::Link { link_type, dest_url, title, id });
    }
    if let Event::Start(Tag::Image { link_type, dest_url, title, id }) = event {
        let dest_url = if destination_is_safe(&dest_url, true) { dest_url } else { CowStr::from("") };
        return Event::Start(Tag::Image { link_type, dest_url, title, id });
    }
    event
}

/// Renders Markdown to an HTML fragment (no document wrapper).
fn render_fragment(markdown: &str) -> String {
    let parser = Parser::new_ext(markdown, options()).map(neutralize);
    let mut out = String::new();
    html::push_html(&mut out, parser);
    out
}

/// Converts Markdown into the two parts of an outgoing mail.
///
/// Input: Markdown source (CommonMark plus tables, strikethrough, task lists,
/// footnotes; a single line break is kept as a line break). Output:
/// [`EmailBody`] whose `html` is a fragment and whose
/// `text` is the source with `\r\n`/`\r` normalized to `\n`. Raw HTML in the
/// source is escaped; unsafe link/image schemes are blanked.
pub fn markdown_to_email(markdown: &str) -> EmailBody {
    EmailBody { html: render_fragment(markdown), text: markdown.replace("\r\n", "\n").replace('\r', "\n") }
}

/// Renders Markdown as a full document for the live preview pane.
///
/// Uses the Block CSP, which already allows `data:` and `kitte-cid:` images, so
/// inline `cid:` images need rewriting by the caller only if it wants them shown
/// (this function rewrites nothing). Input: Markdown. Output: the document.
pub fn markdown_preview(markdown: &str) -> String {
    wrap_document(&render_fragment(markdown), CSP_BLOCK, BodyText::Themed)
}
