//! Outgoing Markdown to email bodies.

use pulldown_cmark::{html, CowStr, Event, Options, Parser, Tag, TagEnd};

use crate::document::{escape_html, wrap_document, BodyText, CSP_BLOCK};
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
pub(crate) fn options() -> Options {
    Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS | Options::ENABLE_FOOTNOTES
}

/// Returns true when a Markdown destination may be emitted for a link or image.
///
/// Allowed: relative references, `http`, `https`, `mailto`, `cid`, and
/// `data:image/*` for images only.
pub(crate) fn destination_is_safe(dest: &str, is_image: bool) -> bool {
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

/// Whether raw inline HTML is a line break tag: `<br>`, `<br/>` or `<br />`,
/// in either case.
fn is_break_tag(raw: &str) -> bool {
    let inner = raw.trim().strip_prefix('<').and_then(|rest| rest.strip_suffix('>')).unwrap_or_default();
    let name = inner.strip_suffix('/').unwrap_or(inner).trim_end();
    name.eq_ignore_ascii_case("br")
}

/// Makes `<br>` inside a table cell a line break.
///
/// A cell of a pipe table is one line of the source, so a break tag is the
/// only way to write a second line in it (a pasted table uses it, see
/// [`crate::pasted`]). Input: the parser's events. Returns them with every
/// inline break tag between a table's start and end replaced by a hard
/// break; anywhere else the tag stays raw HTML, which [`neutralize`] shows
/// as text.
fn table_breaks<'a>(events: impl Iterator<Item = Event<'a>>) -> impl Iterator<Item = Event<'a>> {
    let mut in_table = false;
    events.map(move |event| {
        if let Event::Start(Tag::Table(_)) = event {
            in_table = true;
        } else if let Event::End(TagEnd::Table) = event {
            in_table = false;
        } else if let Event::InlineHtml(raw) = &event {
            if in_table && is_break_tag(raw) {
                return Event::HardBreak;
            }
        }
        event
    })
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

/// The widest image width, in pixels, that `{width=N}` may ask for.
pub(crate) const MAX_IMAGE_WIDTH: u32 = 4096;

/// A width written after an image.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ImageWidth {
    /// So many pixels wide.
    Pixels(u32),
    /// Best fit (`{width=fit}`): as wide as the place it is read in
    /// allows, never wider than the image itself.
    Fit,
}

/// Inline style of an image with a width: never wider than the place it is
/// read in (a narrow phone screen), and its height follows its width.
const SIZED_IMAGE_STYLE: &str = "max-width:100%;height:auto";

/// Reads a width written right after an image: `{width=N}` at the very
/// start of the text, N a whole number of pixels from 1 to
/// [`MAX_IMAGE_WIDTH`], or `{width=fit}`.
///
/// Input: the text that follows the image. Output: the width and the rest
/// of the text, or `None` when the text does not start with a valid width.
fn leading_image_width(text: &str) -> Option<(ImageWidth, &str)> {
    let rest = text.strip_prefix("{width=")?;
    let end = rest.find('}')?;
    let digits = &rest[..end];
    if digits == "fit" {
        return Some((ImageWidth::Fit, &rest[end + 1..]));
    }
    if digits.is_empty() || digits.len() > 4 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let width: u32 = digits.parse().ok()?;
    (1..=MAX_IMAGE_WIDTH).contains(&width).then_some((ImageWidth::Pixels(width), &rest[end + 1..]))
}

/// Gives images followed by `{width=N}` that width.
///
/// Input: the neutralized events of a document. Output: the same events,
/// except that an image whose next event is text starting with a valid
/// width (see [`leading_image_width`]) is replaced by one ready-made
/// `<img>` tag with `width="N"` (none for `{width=fit}`) and
/// [`SIZED_IMAGE_STYLE`], and the `{width=…}` is removed from that text. The alternative text is the text
/// inside the image, as the HTML writer would collect it. Images without a
/// width pass through untouched, so they are written exactly as before.
fn size_images(events: Vec<Event<'_>>) -> Vec<Event<'_>> {
    let mut out: Vec<Event<'_>> = Vec::with_capacity(events.len());
    let mut index = 0;
    while index < events.len() {
        let Event::Start(Tag::Image { dest_url, title, .. }) = &events[index] else {
            out.push(events[index].clone());
            index += 1;
            continue;
        };
        // The image's own end: images can hold images (in the alt text).
        let mut depth = 0usize;
        let mut end = index;
        for (offset, event) in events[index..].iter().enumerate() {
            match event {
                Event::Start(Tag::Image { .. }) => depth += 1,
                Event::End(TagEnd::Image) => {
                    depth -= 1;
                    if depth == 0 {
                        end = index + offset;
                        break;
                    }
                }
                // Every other event is inside or outside the image as it is.
                _ => {}
            }
        }
        let sized = match events.get(end + 1) {
            Some(Event::Text(text)) => leading_image_width(text).map(|(width, rest)| (width, rest.to_string())),
            _ => None,
        };
        let Some((width, rest)) = sized else {
            out.push(events[index].clone());
            index += 1;
            continue;
        };
        let alt: String = events[index + 1..end]
            .iter()
            .filter_map(|event| match event {
                Event::Text(text) | Event::Code(text) => Some(text.as_ref()),
                Event::SoftBreak | Event::HardBreak => Some(" "),
                // Markup inside the alt text has no words of its own.
                _ => None,
            })
            .collect();
        let mut tag = format!("<img src=\"{}\" alt=\"{}\"", escape_html(dest_url), escape_html(&alt));
        if !title.is_empty() {
            tag.push_str(&format!(" title=\"{}\"", escape_html(title)));
        }
        match width {
            ImageWidth::Pixels(pixels) => tag.push_str(&format!(" width=\"{pixels}\"")),
            // No width of its own: the style alone keeps it inside the reader's window.
            ImageWidth::Fit => {}
        }
        tag.push_str(&format!(" style=\"{SIZED_IMAGE_STYLE}\" />"));
        out.push(Event::InlineHtml(CowStr::from(tag)));
        if !rest.is_empty() {
            out.push(Event::Text(CowStr::from(rest)));
        }
        index = end + 2;
    }
    out
}

/// Renders Markdown to an HTML fragment (no document wrapper); tables get
/// their grid lines as inline styles (see [`style_tables`]) and images
/// followed by `{width=N}` that width (see [`size_images`]).
fn render_fragment(markdown: &str) -> String {
    let events: Vec<Event<'_>> = table_breaks(Parser::new_ext(markdown, options())).map(neutralize).collect();
    let mut out = String::new();
    html::push_html(&mut out, size_images(events).into_iter());
    style_tables(out)
}

/// Converts Markdown into the two parts of an outgoing mail.
///
/// Input: Markdown source (CommonMark plus tables, strikethrough, task lists,
/// footnotes; a single line break is kept as a line break; `{width=N}`
/// right after an image sets its width in pixels). Output:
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
