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

/// Inline style of a table: one line between neighbouring cells.
const TABLE_STYLE: &str = "border-collapse:collapse";

/// Inline style of every table cell: a 1px light grey line (readable on
/// white and on dark backgrounds) and padding.
const CELL_STYLE: &str = "border:1px solid #c8ccd1;padding:6px 10px";

/// Inline style of a header cell: a cell, semibold, left-aligned unless the
/// column's own alignment (written after it) says otherwise.
const HEADER_CELL_STYLE: &str = "border:1px solid #c8ccd1;padding:6px 10px;font-weight:600;text-align:left";

/// Gives the tables of a rendered fragment grid lines as inline styles.
///
/// Mail clients drop or ignore `<style>` blocks, so the lines travel on the
/// elements themselves and look the same in the preview, in the mail that is
/// sent and wherever it is read. Input: the HTML writer's output, where a
/// table is `<table>` and a cell is `<th>`/`<td>`, or
/// `<th style="text-align: …">`/`<td style="text-align: …">` for a column
/// with an alignment in the separator row. Output: the fragment with
/// [`TABLE_STYLE`] on each table and [`HEADER_CELL_STYLE`]/[`CELL_STYLE`] on
/// each cell, in front of the column's alignment, which therefore wins.
/// Only the writer produces these tags: the same characters typed as text or
/// code are escaped (`&lt;table&gt;`) and never match.
fn style_tables(fragment: String) -> String {
    if !fragment.contains("<table>") {
        return fragment;
    }
    fragment
        .replace("<table>", &format!("<table style=\"{TABLE_STYLE}\">"))
        .replace("<th style=\"", &format!("<th style=\"{HEADER_CELL_STYLE};"))
        .replace("<td style=\"", &format!("<td style=\"{CELL_STYLE};"))
        .replace("<th>", &format!("<th style=\"{HEADER_CELL_STYLE}\">"))
        .replace("<td>", &format!("<td style=\"{CELL_STYLE}\">"))
}

/// Renders Markdown to an HTML fragment (no document wrapper); tables get
/// their grid lines as inline styles (see [`style_tables`]).
fn render_fragment(markdown: &str) -> String {
    let parser = Parser::new_ext(markdown, options()).map(neutralize);
    let mut out = String::new();
    html::push_html(&mut out, parser);
    style_tables(out)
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
/// Uses the Block CSP, which already allows `data:` and `rimu-cid:` images, so
/// inline `cid:` images need rewriting by the caller only if it wants them shown
/// (this function rewrites nothing). Input: Markdown. Output: the document.
pub fn markdown_preview(markdown: &str) -> String {
    wrap_document(&render_fragment(markdown), CSP_BLOCK, BodyText::Themed)
}
