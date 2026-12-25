//! The original a forward or a reply carries along: building it from a
//! stored message, joining it to the user's text when the draft is sent,
//! finding it again in a message taken back from the outbox, and rendering
//! it for display.
//!
//! Both kinds are one [`QuotedOriginal`]: a header block, the comment
//! [`ORIGINAL_MARKER`], then the original as it is displayed. They differ in
//! the header (a forward's "Forwarded message" block, a reply's one line
//! saying who wrote the original and when) and in that a reply's original
//! sits in a `<blockquote>` ([`REPLY_QUOTE_OPEN`]), so every mail client
//! shows and folds it as quoted text. [`QuotedKind`] tells them apart, read
//! from the header's first line.

use rimu_mime::DisplayBody;
use rimu_model::{Address, DocId, ParsedMessage, QuotedOriginal};
use rimu_render::{
    escape_html, markdown_to_email, render_html, sanitize_for_sending, ColorSupport, ContentPolicy, Layout, Quotes,
    RemoteContent, TrackerList,
};

use crate::encrypted_mail::RemoteLimit;
use crate::error::Result;
use crate::read::DarkModeBody;
use crate::Core;

/// The comment between the user's text and the quoted original in the HTML
/// part of a sent message. Nothing the user writes can produce it (Markdown
/// escapes raw HTML) and a quoted original cannot contain it (the sanitizer
/// drops comments), so the first occurrence is the boundary.
pub(crate) const QUOTED_MARKER: &str = "<!--rimu-quoted-->";

/// The comment between the "Forwarded message" header block and the original
/// itself in a quoted fragment. What is sent has both; where the app shows
/// the original it draws the header itself and renders only what follows.
pub(crate) const ORIGINAL_MARKER: &str = "<!--rimu-original-->";

/// [`QUOTED_MARKER`] as written while the app was called Kitte and, before
/// that, Shide. Messages in the outbox and sent mail taken back for editing
/// may still carry one, so they are read; only the current marker is written.
const LEGACY_QUOTED_MARKERS: [&str; 2] = ["<!--kitte-quoted-->", "<!--shide-quoted-->"];

/// [`ORIGINAL_MARKER`] as written under the app's former names; saved
/// forward drafts may still carry one. Read, never written.
const LEGACY_ORIGINAL_MARKERS: [&str; 2] = ["<!--kitte-original-->", "<!--shide-original-->"];

/// Cut a text at a marker in its current or one of its former spellings,
/// whichever comes first.
///
/// Inputs: the text, the current spelling and the former ones. Returns what
/// precedes and what follows the marker, or `None` when the text has none.
fn split_at_marker<'a>(text: &'a str, current: &str, legacy: &[&str]) -> Option<(&'a str, &'a str)> {
    let spellings = std::iter::once(current).chain(legacy.iter().copied());
    let found = spellings.filter_map(|m| text.find(m).map(|at| (at, m.len()))).min();
    found.map(|(at, len)| (&text[..at], &text[at + len..]))
}

/// The comment between a quoted original and the signature that follows it
/// in the HTML part, when the account puts its signature at the very end.
/// Like [`QUOTED_MARKER`], neither the original nor the signature can
/// contain it.
pub(crate) const SIGNATURE_MARKER: &str = "<!--rimu-signature-->";

/// What separates the user's text from the quoted original in the plain-text part.
const TEXT_SEPARATOR: &str = "\n\n";

/// What separates a quoted original from the signature after it in the
/// plain-text part: a blank line and the conventional `-- ` line.
const TEXT_SIGNATURE_SEPARATOR: &str = "\n\n-- \n";

/// A signature as it is written into a message: the conventional `-- `
/// line, then the signature.
///
/// Input: the account's signature in Markdown. Returns the block in
/// Markdown, or `None` when the signature is blank.
pub(crate) fn signature_block(signature: &str) -> Option<String> {
    let trimmed = signature.trim();
    (!trimmed.is_empty()).then(|| format!("-- \n{trimmed}"))
}

/// A quoted original with a signature after it.
///
/// Inputs: the original and the signature block from [`signature_block`].
/// In the HTML part the block, rendered, follows [`SIGNATURE_MARKER`]; in
/// the plain-text part it follows a blank line, as written. Returns the
/// original to send in place of the bare one.
pub(crate) fn with_signature_after(quoted: &QuotedOriginal, block: &str) -> QuotedOriginal {
    let (_, signature) = block.split_once('\n').unwrap_or(("", block));
    QuotedOriginal {
        html: format!("{}\n{SIGNATURE_MARKER}\n{}", quoted.html, markdown_to_email(block).html),
        text: format!("{}{TEXT_SIGNATURE_SEPARATOR}{signature}\n", quoted.text.trim_end()),
    }
}

/// What became of the signature after a sent message's quoted original
/// when the message was split back into a draft.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SentSignature {
    /// The core had put none there.
    None,
    /// It was cut off both parts: the block as it was written (`-- ` line
    /// first).
    Cut(String),
    /// There is one, but where it starts in the plain-text part is not
    /// certain: both parts keep it, as part of the original.
    LeftIn,
}

/// Take the signature that [`with_signature_after`] added off a quoted
/// original again.
///
/// Inputs: the quoted HTML and text of a sent message, and the signature
/// the message was built with, if that was kept when it was queued (the
/// block, or an empty text for none; `None` for a message of an earlier
/// version). A kept signature is cut off as it was added: the HTML at its
/// last [`SIGNATURE_MARKER`], the text where it ends with that signature
/// (compared with `\n` line endings, as the text has them here; the
/// block returned is the kept one, as it was written), and nothing when
/// none was added. Without one, the message itself is
/// asked ([`find_signature`]); a signature that cannot be placed stays in
/// both parts. Returns the original's HTML and text, and what became of
/// the signature.
fn without_signature_after(
    quoted_html: &str,
    quoted_text: &str,
    recorded: Option<&str>,
) -> (String, String, SentSignature) {
    let whole = |signature| (quoted_html.to_string(), quoted_text.to_string(), signature);
    if recorded == Some("") {
        return whole(SentSignature::None);
    }
    let Some((html, signature_html)) = quoted_html.rsplit_once(SIGNATURE_MARKER) else {
        return whole(SentSignature::None);
    };
    let html = html.strip_suffix('\n').unwrap_or(html);
    let cut = |at: usize, block: String| (html.to_string(), format!("{}\n", &quoted_text[..at]), SentSignature::Cut(block));
    if let Some(block) = recorded {
        // The text here has `\n` line endings, whatever the signature was written with.
        let written = block.replace("\r\n", "\n");
        let (_, signature) = written.split_once('\n').unwrap_or(("", &written));
        let tail = format!("{TEXT_SIGNATURE_SEPARATOR}{signature}");
        if let Some(before) = quoted_text.trim_end().strip_suffix(&tail) {
            return cut(before.len(), block.to_string());
        }
    }
    match find_signature(quoted_text, signature_html, &|block| markdown_to_email(block).html) {
        Some(at) => cut(at, signature_block_at(quoted_text, at)),
        None => whole(SentSignature::LeftIn),
    }
}

/// The signature block that starts at a signature separator of a quoted
/// text.
///
/// Inputs: the quoted text and where the separator starts. Returns the
/// block as [`signature_block`] writes it: the `-- ` line, then the text
/// up to the end, without its last line break.
fn signature_block_at(quoted_text: &str, at: usize) -> String {
    let signature = &quoted_text[at + TEXT_SIGNATURE_SEPARATOR.len()..];
    format!("-- \n{}", signature.strip_suffix('\n').unwrap_or(signature))
}

/// Find where the signature after a quoted original starts in the
/// plain-text part of a message that does not say.
///
/// Inputs: the quoted text, the HTML after [`SIGNATURE_MARKER`] and the
/// function that renders a signature block to HTML. The original and the
/// signature may each hold a signature separator of their own, so every
/// separator is a candidate, the last one first (a signature of one
/// paragraph is found with one rendering): it is the place when the text
/// after it, as a block, renders to exactly that HTML. A message of an
/// earlier version was rendered with other markup (a table had no inline
/// styles then), so failing that, the candidate nearest the end whose
/// rendering shows the same text is taken. A candidate far longer than
/// the HTML it would have to render to is not rendered, nor is any
/// before it: the work is bounded by the signature, not by the quoted
/// text. Returns where the separator starts; with a single separator
/// that one, since the signature was written after one; else `None`
/// when no candidate fits.
fn find_signature(quoted_text: &str, signature_html: &str, render: &dyn Fn(&str) -> String) -> Option<usize> {
    let wanted = signature_html.trim();
    let wanted_text = visible_text(wanted);
    let limit = wanted.len() * 8 + 1024;
    let cuts: Vec<usize> = quoted_text.match_indices(TEXT_SIGNATURE_SEPARATOR).map(|(at, _)| at).collect();
    let mut same_text = None;
    for &at in cuts.iter().rev() {
        if quoted_text.len() - at > limit {
            break;
        }
        let html = render(&signature_block_at(quoted_text, at));
        if html.trim() == wanted {
            return Some(at);
        }
        if same_text.is_none() && visible_text(&html) == wanted_text {
            same_text = Some(at);
        }
    }
    match (same_text, cuts.as_slice()) {
        (Some(at), _) => Some(at),
        (None, [only]) => Some(*only),
        (None, _) => None,
    }
}

/// The text an HTML fragment shows, for comparing two renderings of the
/// same Markdown that differ in markup only.
///
/// Input: the fragment. Returns its text outside tags, with every run of
/// white space as one space. Entities are left as written: both sides
/// come from the same writer.
fn visible_text(html: &str) -> String {
    let mut text = String::with_capacity(html.len());
    let mut in_tag = false;
    for c in html.chars() {
        match c {
            '<' => in_tag = true,
            '>' if in_tag => {
                in_tag = false;
                text.push(' ');
            }
            _ if in_tag => {}
            _ => text.push(c),
        }
    }
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// The first line of a forwarded original, in both parts.
const FORWARD_LINE: &str = "---------- Forwarded message ----------";

/// The opening tag of the quote a reply's original is sent in: the
/// `type="cite"` that mail clients (and Rimu's own quote folding) know as a
/// quoted message, with the quote bar as inline styles, since mail clients
/// drop style blocks.
const REPLY_QUOTE_OPEN: &str =
    "<blockquote type=\"cite\" style=\"margin:0 0 0 0.8ex;border-left:1px solid #c8ccd1;padding-left:1ex\">";

/// The closing tag of [`REPLY_QUOTE_OPEN`].
const REPLY_QUOTE_CLOSE: &str = "</blockquote>";

/// The header line of a reply's original when the original names neither a
/// sender nor a date.
const UNATTRIBUTED_LINE: &str = "Original message:";

/// Which kind of message a quoted original belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QuotedKind {
    /// The original of a forward, under a "Forwarded message" header block.
    Forwarded,
    /// The original of a reply, under a line saying who wrote it.
    Replied,
}

/// A quoted original rendered for display.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QuotedDocument {
    /// A complete, safe HTML document, with `cid:` images rewritten to the
    /// `rimu-cid:` scheme.
    pub document: String,
    /// How the document is shown when the app is dark.
    pub dark_mode: DarkModeBody,
    /// Whether the original is a forward's or a reply's; a fragment without
    /// a header block counts as a forward's, as before replies had one.
    pub kind: QuotedKind,
    /// Who sent the original message: the first sender's display name, or
    /// address when it has no name. Empty when the fragment does not say.
    pub sender: String,
    /// When the original message was sent, Unix seconds, if the fragment says.
    pub date: Option<i64>,
}

/// The original of a forward or a reply and the inline images it needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct CarriedOriginal {
    /// Both parts, each starting with the header block.
    pub quoted: QuotedOriginal,
    /// Content ids of the inline images the HTML refers to as `cid:`.
    pub content_ids: Vec<String>,
}

/// The body of an original as it is sent along.
///
/// Inputs: the body to show for the original (`None` when it has none) and
/// the known-tracker list. An HTML body is sanitized for sending (trackers
/// removed, `cid:` images kept); a plain-text body is escaped into a
/// `white-space: pre-wrap` block. Returns the HTML and the content ids of
/// the inline images it refers to.
fn sendable_body(body: Option<DisplayBody>, trackers: &TrackerList) -> (String, Vec<String>) {
    match body {
        Some(DisplayBody::Html(html)) => {
            let sendable = sanitize_for_sending(&html, trackers);
            (sendable.html, sendable.content_ids)
        }
        Some(DisplayBody::Text(text)) => {
            (format!("<div style=\"white-space:pre-wrap\">{}</div>", escape_html(text.trim())), Vec::new())
        }
        None => (String::new(), Vec::new()),
    }
}

/// Build the quoted original of a forward.
///
/// Inputs: the parsed original, the body to show for it (`None` when it has
/// none) and the known-tracker list. An HTML body is sanitized for sending
/// (trackers removed, `cid:` images kept); a plain-text body is escaped into
/// a `white-space: pre-wrap` block. Returns both parts and the content ids
/// of the inline images to send along.
pub(crate) fn forwarded_original(
    parsed: &ParsedMessage,
    body: Option<DisplayBody>,
    trackers: &TrackerList,
) -> CarriedOriginal {
    let lines = header_lines(&parsed.from, parsed.date, &parsed.subject, &parsed.to);
    let (body_html, content_ids) = sendable_body(body, trackers);
    let header_html = lines.iter().map(|line| escape_html(line)).collect::<Vec<_>>().join("<br>");
    CarriedOriginal {
        quoted: QuotedOriginal {
            html: format!("<div>{header_html}</div><br>\n{ORIGINAL_MARKER}\n{body_html}"),
            text: format!("{}\n\n{}\n", lines.join("\n"), parsed.body_text.trim()),
        },
        content_ids,
    }
}

/// Build the quoted original of a reply.
///
/// Inputs: the parsed original, the body to show for it (`None` when it has
/// none) and the known-tracker list. The header is one line saying who
/// wrote the original and when ([`attribution`]). In the HTML part the
/// original follows as it is displayed (see [`forwarded_original`]) inside
/// [`REPLY_QUOTE_OPEN`]; in the plain-text part its text follows with every
/// line prefixed `> `, whole. Returns both parts and the content ids of the
/// inline images to send along.
pub(crate) fn replied_original(
    parsed: &ParsedMessage,
    body: Option<DisplayBody>,
    trackers: &TrackerList,
) -> CarriedOriginal {
    let line = attribution(&parsed.from, parsed.date);
    let (body_html, content_ids) = sendable_body(body, trackers);
    let mut text = format!("{line}\n\n");
    for quoted in parsed.body_text.trim().lines() {
        let quoted = quoted.trim_end();
        text.push_str(if quoted.is_empty() { ">" } else { "> " });
        text.push_str(quoted);
        text.push('\n');
    }
    CarriedOriginal {
        quoted: QuotedOriginal {
            html: format!(
                "<div>{}</div><br>\n{ORIGINAL_MARKER}\n{REPLY_QUOTE_OPEN}\n{body_html}\n{REPLY_QUOTE_CLOSE}",
                escape_html(&line)
            ),
            text,
        },
        content_ids,
    }
}

/// The line that introduces the original in a reply.
///
/// Inputs: the original's senders and its date (Unix seconds). Returns
/// `On 16 Nov 2026 10:00 UTC, Anna <a@x.io> wrote:`, without the part the
/// original does not have, or [`UNATTRIBUTED_LINE`] when it has neither.
/// [`reply_caption`] reads it back.
fn attribution(from: &[Address], date: Option<i64>) -> String {
    let author = from.first().map(Address::display).unwrap_or_default();
    match (date, author.is_empty()) {
        (Some(date), false) => format!("On {}, {author} wrote:", utc_date(date)),
        (Some(date), true) => format!("On {}:", utc_date(date)),
        (None, false) => format!("{author} wrote:"),
        (None, true) => UNATTRIBUTED_LINE.to_string(),
    }
}

/// Who and when, read from the line [`attribution`] writes.
///
/// Input: the line. Returns the sender's display name (the address when it
/// has none; empty when the line names nobody) and the date, if the line
/// has one.
fn reply_caption(line: &str) -> (String, Option<i64>) {
    if line == UNATTRIBUTED_LINE {
        return (String::new(), None);
    }
    let line = line.strip_suffix(':').unwrap_or(line);
    let dated = line.strip_prefix("On ").and_then(|rest| {
        let end = rest.find(" UTC")? + " UTC".len();
        Some((parse_utc_date(&rest[..end])?, &rest[end..]))
    });
    let (date, author) = match dated {
        Some((date, rest)) => (Some(date), rest.strip_prefix(", ").unwrap_or(rest)),
        None => (None, line),
    };
    let author = author.strip_suffix(" wrote").unwrap_or(author);
    let sender = author.split_once(" <").map_or(author, |(name, _)| name);
    (sender.trim().to_string(), date)
}

/// A reply's original without the quote it is sent in, for showing it in a
/// card of its own.
///
/// Input: what follows the header block of a reply's quoted fragment, with
/// or without a signature after it ([`SIGNATURE_MARKER`]). Returns it
/// without [`REPLY_QUOTE_OPEN`] and its closing tag; a fragment that is not
/// wrapped that way is returned as it is.
fn without_reply_quote(original: &str) -> String {
    let (quote, after) = match original.split_once(SIGNATURE_MARKER) {
        Some((quote, signature)) => (quote, Some(signature)),
        None => (original, None),
    };
    let inner = quote.trim().strip_prefix(REPLY_QUOTE_OPEN).and_then(|rest| rest.strip_suffix(REPLY_QUOTE_CLOSE));
    match (inner, after) {
        (Some(inner), Some(signature)) => format!("{inner}{SIGNATURE_MARKER}{signature}"),
        (Some(inner), None) => inner.to_string(),
        (None, _) => original.to_string(),
    }
}

/// Clean the quoted original of a draft that came from a file.
///
/// Inputs: the HTML fragment and the known-tracker list. The header block,
/// the original and the frame of a reply's quote stay apart as they were
/// written; the text of each is sanitized for sending, as the original of a
/// new reply is. Returns the fragment to store.
pub(crate) fn clean_quoted(html: &str, trackers: &TrackerList) -> String {
    let clean = |html: &str| sanitize_for_sending(html, trackers).html;
    let Some((header, original)) = split_at_marker(html, ORIGINAL_MARKER, &LEGACY_ORIGINAL_MARKERS) else {
        return clean(html);
    };
    let inner = without_reply_quote(original);
    let original = if inner == original {
        clean(original).trim().to_string()
    } else {
        format!("{REPLY_QUOTE_OPEN}\n{}\n{REPLY_QUOTE_CLOSE}", clean(&inner).trim())
    };
    format!("{}\n{ORIGINAL_MARKER}\n{original}", clean(header).trim())
}

/// The lines of the "Forwarded message" header block.
///
/// Inputs: the original's senders, date (Unix seconds), subject and `To`
/// recipients; empty headers are left out. Returns the lines as plain text.
fn header_lines(from: &[Address], date: Option<i64>, subject: &str, to: &[Address]) -> Vec<String> {
    let people = |list: &[Address]| list.iter().map(Address::display).collect::<Vec<_>>().join(", ");
    let mut lines = vec![FORWARD_LINE.to_string()];
    if !from.is_empty() {
        lines.push(format!("From: {}", people(from)));
    }
    if let Some(date) = date {
        lines.push(format!("Date: {}", utc_date(date)));
    }
    lines.push(format!("Subject: {}", subject.trim()));
    if !to.is_empty() {
        lines.push(format!("To: {}", people(to)));
    }
    lines
}

/// A Unix time as `16 Nov 2026 10:00 UTC`.
///
/// Input: seconds since the epoch. Uses the proleptic Gregorian calendar.
fn utc_date(seconds: i64) -> String {
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let days = seconds.div_euclid(86_400);
    let of_day = seconds.rem_euclid(86_400);
    // Civil date from a day count (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let day_of_era = z.rem_euclid(146_097);
    let year_of_era = (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted_month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * shifted_month + 2) / 5 + 1;
    let month = if shifted_month < 10 { shifted_month + 3 } else { shifted_month - 9 };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    format!("{day} {} {year} {:02}:{:02} UTC", MONTHS[(month - 1) as usize], of_day / 3_600, of_day % 3_600 / 60)
}

/// Read a date written by [`utc_date`] back.
///
/// Input: text such as `16 Nov 2026 10:00 UTC`. Returns the Unix seconds, or
/// `None` for anything else.
fn parse_utc_date(text: &str) -> Option<i64> {
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let mut words = text.split_whitespace();
    let day: i64 = words.next()?.parse().ok()?;
    let month_name = words.next()?;
    let month = MONTHS.iter().position(|name| *name == month_name)? as i64 + 1;
    let year: i64 = words.next()?.parse().ok()?;
    let (hours, minutes) = words.next()?.split_once(':')?;
    let (hours, minutes): (i64, i64) = (hours.parse().ok()?, minutes.parse().ok()?);
    if words.next() != Some("UTC") || words.next().is_some() {
        return None;
    }
    if !(1..=31).contains(&day) || !(0..24).contains(&hours) || !(0..60).contains(&minutes) {
        return None;
    }
    // Day count from a civil date (Howard Hinnant's algorithm).
    let shifted_year = if month <= 2 { year - 1 } else { year };
    let era = shifted_year.div_euclid(400);
    let year_of_era = shifted_year.rem_euclid(400);
    let day_of_year = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    let days = era * 146_097 + day_of_era - 719_468;
    Some(days * 86_400 + hours * 3_600 + minutes * 60)
}

/// Cut a quoted fragment into its header block and the original.
///
/// Input: the quoted HTML. Returns the "Forwarded message" block (empty
/// when the fragment has no [`ORIGINAL_MARKER`]) and what follows it.
fn split_header(quoted_html: &str) -> (&str, &str) {
    match split_at_marker(quoted_html, ORIGINAL_MARKER, &LEGACY_ORIGINAL_MARKERS) {
        Some((header, original)) => (header, original),
        None => ("", quoted_html),
    }
}

/// The lines of a header block.
///
/// Input: the block as [`forwarded_original`] and [`replied_original`]
/// write it (escaped lines joined by `<br>` in one `<div>`). Returns the
/// lines as plain text; none for an empty block.
fn header_block_lines(header_html: &str) -> Vec<String> {
    let inner = header_html.trim().trim_start_matches("<div>");
    let inner = inner.split("</div>").next().unwrap_or_default();
    if inner.is_empty() {
        return Vec::new();
    }
    inner.split("<br>").map(unescape_html).collect()
}

/// Which kind of original a header block introduces, who wrote it and when.
///
/// Input: the block. A block that starts with the "Forwarded message" line,
/// and an empty one, is a forward's: the first sender's display name (the
/// address when it has none; empty when there is no `From` line) and the
/// date, if the block has one. Any other block is a reply's, read by
/// [`reply_caption`]. Returns the kind, the sender and the date.
fn header_caption(header_html: &str) -> (QuotedKind, String, Option<i64>) {
    let lines = header_block_lines(header_html);
    match lines.first() {
        Some(first) if first != FORWARD_LINE => {
            let (sender, date) = reply_caption(first);
            return (QuotedKind::Replied, sender, date);
        }
        Some(_) | None => {}
    }
    let mut sender = String::new();
    let mut date = None;
    for line in lines {
        if let Some(from) = line.strip_prefix("From: ") {
            let first = from.split_once(" <").map_or(from, |(name, _)| name);
            sender = first.split(", ").next().unwrap_or_default().trim().to_string();
        } else if let Some(written) = line.strip_prefix("Date: ") {
            date = parse_utc_date(written);
        }
    }
    (QuotedKind::Forwarded, sender, date)
}

/// Undo [`escape_html`].
///
/// Input: escaped text. Returns it with the five character references
/// `escape_html` writes turned back into their characters.
fn unescape_html(text: &str) -> String {
    text.replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'").replace("&amp;", "&")
}

/// The HTML part of a message with a quoted original.
///
/// Inputs: the user's text rendered as HTML and the quoted fragment. Returns
/// the text, the marker and the fragment, in that order.
pub(crate) fn join_html(note_html: &str, quoted_html: &str) -> String {
    format!("{note_html}{QUOTED_MARKER}\n{quoted_html}")
}

/// The plain-text part of a message with a quoted original.
///
/// Inputs: the user's Markdown as written and the quoted text. Returns the
/// Markdown, a blank line and the quoted text.
pub(crate) fn join_text(markdown: &str, quoted_text: &str) -> String {
    format!("{markdown}{TEXT_SEPARATOR}{quoted_text}")
}

/// Split the HTML part of a message at the quoted-original marker.
///
/// Input: the HTML part. Returns the user's part and, when the marker is
/// there, the quoted fragment after it.
pub(crate) fn split_html(html: &str) -> (&str, Option<&str>) {
    match split_at_marker(html, QUOTED_MARKER, &LEGACY_QUOTED_MARKERS) {
        Some((note, quoted)) => {
            (note, Some(quoted.strip_prefix("\r\n").or(quoted.strip_prefix('\n')).unwrap_or(quoted)))
        }
        None => (html, None),
    }
}

/// Split a message this app sent back into the Markdown the user wrote and
/// the quoted original.
///
/// Inputs: the HTML part (`None` for a text-only message) and the plain-text
/// part, both with `\n` line endings. Without the marker in the HTML the
/// whole text is the Markdown. With it, the text is cut before the quoted
/// text's first line: of every place that line follows a blank line, the one
/// whose text before it renders to exactly the HTML before the marker, else
/// the first (that line is the first of the fragment's header block: the
/// "Forwarded message" line, or a reply's line saying who wrote the
/// original); when the line is not found, the whole text stays the Markdown
/// and the quoted text is empty. A signature the account put after the
/// original is left out: it is added again when the message is sent again.
/// Returns the Markdown and the quoted original, if any.
#[cfg(test)]
pub(crate) fn split_sent(html: Option<&str>, text: &str) -> (String, Option<QuotedOriginal>) {
    let (markdown, quoted, _) = split_sent_with_signature(html, text, None);
    (markdown, quoted)
}

/// As [`split_sent`], saying what became of the signature after the
/// original.
///
/// Inputs: as [`split_sent`], and the signature the message was built
/// with, if the outbox kept it (see [`without_signature_after`]). Returns
/// the Markdown, the quoted original, if any, and what became of the
/// signature the core had put after it.
pub(crate) fn split_sent_with_signature(
    html: Option<&str>,
    text: &str,
    recorded: Option<&str>,
) -> (String, Option<QuotedOriginal>, SentSignature) {
    let Some((note_html, Some(quoted_html))) = html.map(split_html) else {
        return (text.to_string(), None, SentSignature::None);
    };
    let first_line =
        header_block_lines(split_header(quoted_html).0).into_iter().next().unwrap_or_else(|| FORWARD_LINE.to_string());
    let boundary = format!("{TEXT_SEPARATOR}{first_line}");
    let cuts: Vec<usize> = text.match_indices(&boundary).map(|(at, _)| at).collect();
    let exact = cuts.iter().find(|&&at| markdown_to_email(&text[..at]).html.trim() == note_html.trim());
    let (markdown, quoted_text) = match exact.or(cuts.first()) {
        Some(&at) => (&text[..at], &text[at + TEXT_SEPARATOR.len()..]),
        None => (text, ""),
    };
    let (html, text, signature) = without_signature_after(quoted_html, quoted_text, recorded);
    (markdown.to_string(), Some(QuotedOriginal { html, text }), signature)
}

impl Core {
    /// Render a draft's quoted original for display.
    ///
    /// Inputs: the quoted HTML fragment and the message the draft forwards
    /// or answers, if known. The original goes through the same sanitizer
    /// as received mail, so `cid:` images become `rimu-cid:` ones (served by
    /// the app from the draft's inline images); its header block (a
    /// forward's "Forwarded message" lines, a reply's line saying who wrote
    /// the original) is left out of the document and reported as kind,
    /// sender and date instead, for the app to draw, and a reply's original
    /// is shown without the quote it is sent in. Remote content is blocked
    /// unless the original message's sender is always allowed (see
    /// [`Core::set_remote_sender`]) and the original message passes the
    /// same check as when it is read (verified by the account's provider,
    /// not in Junk; see [`crate::SenderTrust`]); an original that was
    /// encrypted never loads any, and an original message that is gone
    /// counts as unknown. Returns the document and how to show it in
    /// dark appearance.
    pub fn render_quoted(&self, html: &str, original: Option<DocId>) -> Result<QuotedDocument> {
        let always = match original {
            Some(doc_id) => match self.readable_message(doc_id) {
                Ok(raw) => match self.remote_limit(doc_id)? {
                    RemoteLimit::None => self.sender_rule(doc_id, &raw)?.always,
                    // As in the reader: nothing of decrypted mail loads by a rule.
                    RemoteLimit::OnRequest | RemoteLimit::Never => false,
                },
                Err(_) => false,
            },
            None => false,
        };
        let remote_content = if always { RemoteContent::Allow } else { RemoteContent::Block };
        let (trackers, _) = self.tracker_lists().current();
        Ok(quoted_document(
            html,
            &ContentPolicy { remote_content, trackers: &trackers, quotes: Quotes::Keep, layout: Layout::AsSent },
        ))
    }
}

/// Render a quoted HTML fragment as a document.
///
/// Inputs: the fragment and the content policy. The header block is not
/// part of the document. Returns the document, how to show it in dark
/// appearance, and the header's sender and date.
pub(crate) fn quoted_document(html: &str, policy: &ContentPolicy<'_>) -> QuotedDocument {
    let (header, original) = split_header(html);
    let (kind, sender, date) = header_caption(header);
    let rendered = match kind {
        QuotedKind::Forwarded => render_html(original, policy),
        // The card shows a reply's original as it was, without the quote bar it is sent with.
        QuotedKind::Replied => render_html(&without_reply_quote(original), policy),
    };
    QuotedDocument {
        kind,
        sender,
        date,
        document: rendered.document,
        dark_mode: match rendered.color_support {
            ColorSupport::DeclaresDark | ColorSupport::Unstyled => DarkModeBody::FollowsApp,
            ColorSupport::LightOnly => DarkModeBody::LightPaper,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A parsed message from Anna with the given text.
    fn parsed(body_text: &str) -> ParsedMessage {
        ParsedMessage {
            from: vec![Address { name: Some("Anna <b>".into()), email: Some("a@x.io".into()) }],
            date: Some(0),
            subject: " Lunch & more ".into(),
            body_text: body_text.into(),
            ..ParsedMessage::default()
        }
    }

    #[test]
    fn written_dates_read_back() {
        for seconds in [0, 951_782_340, 951_782_400, 1_794_823_200, -86_400, 4_102_444_800] {
            assert_eq!(parse_utc_date(&utc_date(seconds)), Some(seconds), "{}", utc_date(seconds));
        }
        for bad in ["", "16 Nov 2026", "16 Nov 2026 10:00", "32 Nov 2026 10:00 UTC", "16 Nev 2026 10:00 UTC", "x"] {
            assert_eq!(parse_utc_date(bad), None, "{bad}");
        }
    }

    #[test]
    fn the_header_block_gives_the_sender_and_date_and_stays_out_of_the_document() {
        let original = forwarded_original(
            &parsed("Pizza?"),
            Some(DisplayBody::Html("<p>Pizza?</p>".into())),
            &TrackerList::bundled(),
        );
        let trackers = TrackerList::bundled();
        let policy = ContentPolicy {
            remote_content: RemoteContent::Block,
            trackers: &trackers,
            quotes: Quotes::Keep,
            layout: Layout::AsSent,
        };
        let shown = quoted_document(&original.quoted.html, &policy);
        // The name ends where the address starts, so this odd name is cut at its own " <".
        assert_eq!((shown.sender.as_str(), shown.date), ("Anna", Some(0)));
        assert!(shown.document.contains("<p>Pizza?</p>") && !shown.document.contains("Forwarded message"));

        // A sender without a name is shown by address; a fragment without a header has neither.
        assert_eq!(
            header_caption(&format!("<div>{FORWARD_LINE}<br>From: a@x.io, Bob &lt;b@x.io&gt;</div><br>")),
            (QuotedKind::Forwarded, "a@x.io".to_string(), None)
        );
        let bare = quoted_document("<p>Body</p>", &policy);
        assert_eq!((bare.kind, bare.sender.as_str(), bare.date), (QuotedKind::Forwarded, "", None));
        assert!(bare.document.contains("<p>Body</p>"));
    }

    #[test]
    fn the_line_above_a_replys_original_reads_back() {
        let anna = [Address { name: Some("Lee, Anna".into()), email: Some("a@x.io".into()) }];
        let bare = [Address { name: None, email: Some("a@x.io".into()) }];
        for (from, date, line, sender) in [
            (&anna[..], Some(1_794_823_200), "On 16 Nov 2026 10:00 UTC, Lee, Anna <a@x.io> wrote:", "Lee, Anna"),
            (&anna[..], None, "Lee, Anna <a@x.io> wrote:", "Lee, Anna"),
            (&bare[..], Some(0), "On 1 Jan 1970 00:00 UTC, a@x.io wrote:", "a@x.io"),
            (&[][..], Some(0), "On 1 Jan 1970 00:00 UTC:", ""),
            (&[][..], None, "Original message:", ""),
        ] {
            assert_eq!(attribution(from, date), line);
            assert_eq!(reply_caption(line), (sender.to_string(), date), "{line}");
            assert_eq!(
                header_caption(&format!("<div>{}</div><br>", escape_html(line))),
                (QuotedKind::Replied, sender.to_string(), date)
            );
        }
        // A name that only looks like the dated form is a name.
        assert_eq!(reply_caption("On Call <o@x.io> wrote:"), ("On Call".to_string(), None));
    }

    /// A draft from a file keeps its parts and loses what may not be sent.
    #[test]
    fn a_quoted_original_from_a_file_is_cleaned() {
        let trackers = &*TrackerList::bundled();
        let evil = "<script>x()</script><p onclick=\"x()\">Hi</p>";
        let reply = format!("<div>On</div><br>{ORIGINAL_MARKER}\n{REPLY_QUOTE_OPEN}\n{evil}\n{REPLY_QUOTE_CLOSE}");
        for html in [reply.clone(), format!("{evil}{ORIGINAL_MARKER}{evil}"), evil.to_string()] {
            let cleaned = clean_quoted(&html, trackers);
            assert!(!cleaned.contains("script") && !cleaned.contains("onclick"), "{cleaned}");
            assert!(cleaned.contains("Hi"));
            assert_eq!(cleaned.contains(ORIGINAL_MARKER), html.contains(ORIGINAL_MARKER));
            assert_eq!(clean_quoted(&cleaned, trackers), cleaned, "cleaning again changes nothing");
        }
        let cleaned = clean_quoted(&reply, trackers);
        let (_, original) = split_at_marker(&cleaned, ORIGINAL_MARKER, &[]).unwrap();
        assert!(without_reply_quote(original).trim().starts_with("<p"), "the frame of the quote is still known");
    }

    #[test]
    fn a_replys_original_is_shown_without_its_quote_and_keeps_a_signature_after_it() {
        let original = replied_original(
            &parsed("Pizza?"),
            Some(DisplayBody::Html("<p>Pizza?</p>".into())),
            &TrackerList::bundled(),
        );
        assert_eq!(
            original.quoted.html,
            format!(
                "<div>On 1 Jan 1970 00:00 UTC, Anna &lt;b&gt; &lt;a@x.io&gt; wrote:</div><br>\n{ORIGINAL_MARKER}\n\
                 {REPLY_QUOTE_OPEN}\n<p>Pizza?</p>\n{REPLY_QUOTE_CLOSE}"
            )
        );
        assert_eq!(original.quoted.text, "On 1 Jan 1970 00:00 UTC, Anna <b> <a@x.io> wrote:\n\n> Pizza?\n");
        let (_, body) = split_header(&original.quoted.html);
        assert_eq!(without_reply_quote(body).trim(), "<p>Pizza?</p>");
        let signed = with_signature_after(&original.quoted, "-- \nMe");
        let (_, body) = split_header(&signed.html);
        let shown = without_reply_quote(body);
        assert!(!shown.contains("blockquote") && shown.contains(SIGNATURE_MARKER) && shown.contains("Me"), "{shown}");
        assert_eq!(without_reply_quote("<p>as it is</p>"), "<p>as it is</p>");
    }

    #[test]
    fn dates_are_written_in_utc() {
        assert_eq!(utc_date(1_794_823_200), "16 Nov 2026 10:00 UTC");
        assert_eq!(utc_date(0), "1 Jan 1970 00:00 UTC");
        assert_eq!(utc_date(951_782_399), "28 Feb 2000 23:59 UTC");
        assert_eq!(utc_date(951_782_400), "29 Feb 2000 00:00 UTC");
    }

    #[test]
    fn a_plain_text_original_is_escaped_under_an_escaped_header() {
        let original = forwarded_original(
            &parsed("Pizza <now>?\n"),
            Some(DisplayBody::Text("Pizza <now>?\n".into())),
            &TrackerList::bundled(),
        );
        assert_eq!(
            original.quoted.text,
            "---------- Forwarded message ----------\nFrom: Anna <b> <a@x.io>\nDate: 1 Jan 1970 00:00 UTC\nSubject: Lunch & more\n\nPizza <now>?\n"
        );
        assert_eq!(
            original.quoted.html,
            "<div>---------- Forwarded message ----------<br>From: Anna &lt;b&gt; &lt;a@x.io&gt;<br>\
             Date: 1 Jan 1970 00:00 UTC<br>Subject: Lunch &amp; more</div><br>\n<!--rimu-original-->\n\
             <div style=\"white-space:pre-wrap\">Pizza &lt;now&gt;?</div>"
        );
        assert!(original.content_ids.is_empty());
    }

    #[test]
    fn an_html_original_keeps_its_markup_and_names_its_inline_images() {
        let html = "<table bgcolor=\"#fff\"><tr><td><img src=\"cid:logo@x\"><script>x()</script>Hi</td></tr></table>";
        let original = forwarded_original(&parsed("Hi"), Some(DisplayBody::Html(html.into())), &TrackerList::bundled());
        assert!(original.quoted.html.ends_with(
            "<table bgcolor=\"#fff\"><tbody><tr><td><img src=\"cid:logo%40x\">Hi</td></tr></tbody></table>"
        ));
        assert_eq!(original.content_ids, ["logo@x"]);
        assert!(original.quoted.text.ends_with("\n\nHi\n"));
    }

    #[test]
    fn sent_parts_split_back_into_the_note_and_the_original() {
        let quoted = QuotedOriginal {
            html: "<div>---------- Forwarded message ----------</div><p>Body</p>".into(),
            text: "---------- Forwarded message ----------\nFrom: Anna\n\nBody\n".into(),
        };
        for markdown in ["\n\n", "See below.", "Hi\n\n-- \nGleb\n", ""] {
            let html = join_html(&markdown_to_email(markdown).html, &quoted.html);
            let text = join_text(markdown, &quoted.text);
            assert_eq!(split_sent(Some(&html), &text), (markdown.to_string(), Some(quoted.clone())), "{markdown:?}");
        }
    }

    #[test]
    fn a_note_that_quotes_the_forward_line_is_not_cut_short() {
        let quoted = QuotedOriginal { html: "<p>Body</p>".into(), text: format!("{FORWARD_LINE}\n\nBody\n") };
        let markdown = format!("Earlier I got this:\n\n{FORWARD_LINE}\n\nand now this one.");
        let html = join_html(&markdown_to_email(&markdown).html, &quoted.html);
        let text = join_text(&markdown, &quoted.text);
        assert_eq!(split_sent(Some(&html), &text), (markdown, Some(quoted)));
    }

    #[test]
    fn a_signature_after_the_original_is_taken_off_again() {
        let quoted = QuotedOriginal {
            html: "<div>---------- Forwarded message ----------</div><p>Body</p>".into(),
            text: "---------- Forwarded message ----------\nFrom: Anna\n\nBody\n\n-- \nAnna\n".into(),
        };
        assert_eq!(signature_block(" \n"), None);
        let block = signature_block("Best,\nGleb\n").unwrap();
        assert_eq!(block, "-- \nBest,\nGleb");
        let signed = with_signature_after(&quoted, &block);
        assert!(signed.html.starts_with(&format!("{}\n<!--rimu-signature-->\n<p>", quoted.html)), "{}", signed.html);
        assert_eq!(signed.text, format!("{}\n\n-- \nBest,\nGleb\n", quoted.text.trim_end()));
        // The original's own "-- " line is not mistaken for the added one.
        for markdown in ["See below.", "\n\n"] {
            let html = join_html(&markdown_to_email(markdown).html, &signed.html);
            let text = join_text(markdown, &signed.text);
            assert_eq!(split_sent(Some(&html), &text), (markdown.to_string(), Some(quoted.clone())), "{markdown:?}");
        }
    }

    /// A forwarded original whose text has a signature of its own.
    fn original_with_a_signature() -> QuotedOriginal {
        QuotedOriginal {
            html: "<div>---------- Forwarded message ----------</div><p>Body</p>".into(),
            text: "---------- Forwarded message ----------\nFrom: Anna\n\nBody\n\n-- \nAnna\n".into(),
        }
    }

    /// A signature with a table and a signature separator of its own.
    const TABLE_SIGNATURE: &str = "Footer test\n\n| Phone |\n| --- |\n| 1234 |\n\n-- \nOther contact";

    #[test]
    fn a_signature_kept_at_queue_time_is_cut_off_as_it_was_added() {
        let quoted = original_with_a_signature();
        let block = signature_block(TABLE_SIGNATURE).unwrap();
        let signed = with_signature_after(&quoted, &block);
        // However the HTML after the marker reads: the kept block decides.
        for html in [signed.html.clone(), signed.html.replace("1234", "5678").replace(" style=\"", " data-was=\"")] {
            assert_eq!(
                without_signature_after(&html, &signed.text, Some(&block)),
                (quoted.html.clone(), quoted.text.clone(), SentSignature::Cut(block.clone()))
            );
        }
        // None was added: a marker the original brought along is the original's.
        assert_eq!(
            without_signature_after(&signed.html, &signed.text, Some("")),
            (signed.html.clone(), signed.text.clone(), SentSignature::None)
        );
        // The last marker is the one that was added.
        let twice = with_signature_after(&signed, "-- \nGleb");
        assert_eq!(
            without_signature_after(&twice.html, &twice.text, Some("-- \nGleb")),
            (signed.html.clone(), signed.text.clone(), SentSignature::Cut("-- \nGleb".into()))
        );
    }

    /// A signature written with `\r\n` line endings is cut off by what
    /// was kept, as one written with `\n` is: the text part is compared
    /// with `\n` endings. Its unused link definition makes it far longer
    /// than its HTML, so a search of the message would not find it.
    #[test]
    fn a_kept_signature_is_cut_off_whatever_its_line_endings() {
        let quoted = original_with_a_signature();
        let unused = format!("[unused]: https://example.org/{}", "a".repeat(3_000));
        for ending in ["\n", "\r\n"] {
            let signature = ["Footer test", "", "-- ", "Other contact", "", unused.as_str()].join(ending);
            let block = signature_block(&signature).unwrap();
            let signed = with_signature_after(&quoted, &block);
            // As Cancel reads the text part.
            let text = signed.text.replace("\r\n", "\n");
            assert_eq!(
                without_signature_after(&signed.html, &text, Some(&block)),
                (quoted.html.clone(), quoted.text.clone(), SentSignature::Cut(block.clone())),
                "{ending:?}"
            );
            // Without the kept block no candidate is short enough to render.
            assert_eq!(without_signature_after(&signed.html, &text, None).2, SentSignature::LeftIn, "{ending:?}");
        }
    }

    #[test]
    fn a_signature_that_was_not_kept_is_found_in_the_message() {
        let quoted = original_with_a_signature();
        for signature in ["Gleb", "Best,\nGleb", "Footer test\n\n-- \nOther contact", TABLE_SIGNATURE] {
            let block = signature_block(signature).unwrap();
            let signed = with_signature_after(&quoted, &block);
            let found = (quoted.html.clone(), quoted.text.clone(), SentSignature::Cut(block.clone()));
            assert_eq!(without_signature_after(&signed.html, &signed.text, None), found, "{signature:?}");
            // As an earlier version rendered it: the same text in other markup.
            let earlier = strip_styles(&signed.html);
            assert_eq!(without_signature_after(&earlier, &signed.text, None), found, "{signature:?}, earlier markup");
        }
    }

    /// An HTML fragment without any `style` attribute.
    fn strip_styles(html: &str) -> String {
        let mut out = String::new();
        let mut rest = html;
        while let Some(at) = rest.find(" style=\"") {
            out.push_str(&rest[..at]);
            let value = &rest[at + " style=\"".len()..];
            rest = &value[value.find('"').map_or(value.len(), |end| end + 1)..];
        }
        out.push_str(rest);
        out
    }

    #[test]
    fn a_signature_that_cannot_be_placed_stays_in_both_parts() {
        let quoted = original_with_a_signature();
        let signed = with_signature_after(&quoted, &signature_block(TABLE_SIGNATURE).unwrap());
        // The HTML shows other text than any candidate renders to.
        let other = signed.html.replace("1234", "5678");
        assert_eq!(
            without_signature_after(&other, &signed.text, None),
            (other.clone(), signed.text.clone(), SentSignature::LeftIn)
        );
        // With one separator in the text there is nothing to choose between.
        let plain = QuotedOriginal { html: "<p>Body</p>".into(), text: format!("{FORWARD_LINE}\n\nBody\n") };
        let signed = with_signature_after(&plain, "-- \nGleb");
        let other = signed.html.replace("Gleb", "G.");
        assert_eq!(
            without_signature_after(&other, &signed.text, None),
            (plain.html.clone(), plain.text.clone(), SentSignature::Cut("-- \nGleb".into()))
        );
        // A marker without a signature in the text: nothing is cut from either part.
        assert_eq!(
            without_signature_after(&signed.html, &plain.text, None),
            (signed.html.clone(), plain.text.clone(), SentSignature::LeftIn)
        );
    }

    #[test]
    fn finding_a_signature_renders_no_more_than_the_signature_needs() {
        use std::cell::Cell;
        /// A quoted text of that many sections, each with a signature
        /// separator, and a signature after it.
        fn long_forward(sections: usize, signature: &str) -> QuotedOriginal {
            let mut text = format!("{FORWARD_LINE}\n");
            for section in 0..sections {
                text.push_str(&format!("\nSection {section} of a long thread, with words to fill a line of text up.\n\n-- \nSender {section}\n"));
            }
            let quoted = QuotedOriginal { html: "<p>Body</p>".into(), text };
            with_signature_after(&quoted, &signature_block(signature).unwrap())
        }
        /// How many candidates are rendered, and how many bytes, to find
        /// the signature of a message.
        fn work(signed: &QuotedOriginal, signature_html: &str) -> (usize, usize, Option<usize>) {
            let (renders, bytes) = (Cell::new(0), Cell::new(0));
            let found = find_signature(&signed.text, signature_html, &|block| {
                renders.set(renders.get() + 1);
                bytes.set(bytes.get() + block.len());
                markdown_to_email(block).html
            });
            (renders.get(), bytes.get(), found)
        }
        for sections in [400, 1_600] {
            // A signature of one paragraph: the last candidate, one rendering.
            let signed = long_forward(sections, "Gleb");
            let html = signed.html.rsplit_once(SIGNATURE_MARKER).unwrap().1;
            let (renders, _, found) = work(&signed, html);
            assert_eq!(renders, 1, "{sections} sections");
            assert_eq!(found, signed.text.rfind(TEXT_SIGNATURE_SEPARATOR));

            // One with a separator inside it: two.
            let signed = long_forward(sections, "Footer test\n\n-- \nOther contact");
            let html = signed.html.rsplit_once(SIGNATURE_MARKER).unwrap().1;
            let (renders, _, found) = work(&signed, html);
            assert_eq!(renders, 2, "{sections} sections");
            assert_eq!(signature_block_at(&signed.text, found.unwrap()), "-- \nFooter test\n\n-- \nOther contact");
        }
        // HTML no candidate renders to: the work does not grow with the thread.
        let unknown = "<p>Nothing like it</p>";
        let short = work(&long_forward(400, "Gleb"), unknown);
        let long = work(&long_forward(1_600, "Gleb"), unknown);
        assert_eq!(short.2, None);
        assert_eq!(long.2, None);
        assert_eq!(long.0, short.0, "as many candidates, however long the thread");
        // (The sections of the longer thread have longer numbers in them.)
        assert!(short.1 <= 16 * 1024 && long.1 <= 16 * 1024, "{short:?} {long:?}");
    }

    #[test]
    fn a_message_without_the_marker_is_all_markdown() {
        assert_eq!(split_sent(Some("<p>Hi</p>"), "Hi"), ("Hi".to_string(), None));
        assert_eq!(split_sent(None, "Hi"), ("Hi".to_string(), None));
        assert_eq!(split_html("<p>Hi</p>"), ("<p>Hi</p>", None));
    }

    /// Drafts and outbox messages saved while the app was called Kitte or
    /// Shide carry the markers in their old spelling and are cut at them all
    /// the same.
    #[test]
    fn markers_written_before_the_rename_are_still_found() {
        for name in ["kitte", "shide"] {
            let old = format!(
                "<p>FYI</p>\n<!--{name}-quoted-->\n<div>From: Anna</div><br>\n<!--{name}-original-->\n<p>Body</p>"
            );
            let (note, quoted) = split_html(&old);
            assert_eq!(note, "<p>FYI</p>\n", "{name}");
            let quoted = quoted.expect("the old marker is a boundary");
            assert_eq!(split_header(quoted), ("<div>From: Anna</div><br>\n", "\n<p>Body</p>"), "{name}");
        }
        // What is written today uses the new spelling only.
        let new = join_html("<p>FYI</p>\n", "<p>Body</p>");
        assert!(new.contains("<!--rimu-quoted-->") && !new.contains("shide") && !new.contains("kitte"));
        assert_eq!(split_html(&new), ("<p>FYI</p>\n", Some("<p>Body</p>")));
        // The first marker wins whichever spelling it has.
        let both = "a<!--rimu-quoted-->b<!--shide-quoted-->c";
        assert_eq!(split_html(both), ("a", Some("b<!--shide-quoted-->c")));
        let older_first = "a<!--shide-quoted-->b<!--kitte-quoted-->c";
        assert_eq!(split_html(older_first), ("a", Some("b<!--kitte-quoted-->c")));
    }

    #[test]
    fn a_text_part_without_the_forward_line_stays_whole() {
        let html = join_html("<p>Hi</p>\n", "<p>Body</p>");
        assert_eq!(
            split_sent(Some(&html), "Hi"),
            ("Hi".to_string(), Some(QuotedOriginal { html: "<p>Body</p>".into(), text: String::new() }))
        );
    }
}
