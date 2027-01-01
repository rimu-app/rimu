//! The subject of an encrypted message at the top of its text.
//!
//! The real subject of an encrypted message is inside the encryption (see
//! [`crate::protect`]). For a reader whose mail program does not look
//! there, it is written once more above the text, in parts marked
//! `hp-legacy-display="1"` (RFC 9788, "Legacy Display Elements"). A program that knows the
//! standard, as Rimu does, shows the subject where it belongs and leaves
//! those lines out.

use mail_builder::headers::content_type::ContentType;
use mail_parser::{Message, MessageParser, MessagePart, PartKind};

use crate::charset::part_text;
use crate::entity_writer::leaf;
use crate::html_tags::tags;
use crate::signed::with_body_entity;

/// The parameter that marks a part whose text starts with such lines.
const MARK: &str = "hp-legacy-display";

/// The class of the element that holds them in an HTML part.
const HTML_CLASS: &str = "header-protection-legacy-display";

/// A part of a message with the entity that takes its place.
pub(crate) type Replacement<'m> = (MessagePart<'m>, Vec<u8>);

/// Write a message again with some of its parts replaced.
///
/// Inputs: the raw message and the parts to replace, which must not
/// contain each other. A replaced root part keeps the message's header
/// apart from the `Content-` fields. Returns the new message, or `None`
/// when there is nothing to replace.
pub(crate) fn with_parts_replaced(raw: &[u8], mut replaced: Vec<Replacement<'_>>) -> Option<Vec<u8>> {
    if replaced.is_empty() {
        return None;
    }
    if let [(part, entity)] = replaced.as_slice() {
        if part.parent().is_none() {
            return Some(with_body_entity(raw, entity));
        }
    }
    replaced.sort_by_key(|(part, _)| part.offset_header());
    let mut out = Vec::with_capacity(raw.len() + raw.len() / 8);
    let mut copied = 0;
    for (part, entity) in &replaced {
        out.extend_from_slice(raw.get(copied..part.offset_header() as usize)?);
        out.extend_from_slice(entity);
        copied = part.offset_end() as usize;
    }
    out.extend_from_slice(raw.get(copied..)?);
    Some(out)
}

/// Whether a part is HTML, plain text or neither.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TextKind {
    /// `text/plain`.
    Plain,
    /// `text/html`.
    Html,
}

/// The kind of text a part holds.
///
/// Input: the part. Returns `None` for a part that is neither plain text
/// nor HTML, a calendar among them.
fn text_kind(part: &MessagePart<'_>) -> Option<TextKind> {
    match part.kind() {
        PartKind::Html => Some(TextKind::Html),
        PartKind::Text => {
            (part.content_type().is_none() || part.is_content_type("text", "plain")).then_some(TextKind::Plain)
        }
        PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => None,
    }
}

/// The parts of a message that are its text: the plain one and the HTML
/// one, each once, attachments left out.
fn text_parts<'m>(msg: &'m Message<'_>) -> Vec<(MessagePart<'m>, TextKind)> {
    let mut parts: Vec<(MessagePart<'m>, TextKind)> = Vec::new();
    for part in msg.text_body().chain(msg.html_body()) {
        let Some(kind) = text_kind(&part) else { continue };
        if !parts.iter().any(|(known, _)| known.id() == part.id()) {
            parts.push((part, kind));
        }
    }
    parts
}

/// Write a text part.
///
/// Inputs: its kind, its text and whether it starts with the subject for
/// programs that do not read the inner header. Returns the entity.
fn text_entity(kind: TextKind, text: &str, marked: bool) -> Vec<u8> {
    let name = match kind {
        TextKind::Plain => "text/plain",
        TextKind::Html => "text/html",
    };
    let mut content_type = ContentType::new(name).attribute("charset", "utf-8");
    if marked {
        content_type = content_type.attribute(MARK, "1");
    }
    leaf(&content_type, None, None, text.as_bytes())
}

/// Text as it is written in HTML.
fn escaped(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// Where the content of an HTML document starts: after its `<body>` tag,
/// or at the start when it has none.
fn html_content_start(html: &str) -> usize {
    tags(html).find(|tag| tag.is("body") && !tag.closes).map_or(0, |tag| tag.range.end)
}

/// Put a message's subject at the top of its text.
///
/// Input: the raw message. Its plain text starts with the subject and an
/// empty line, its HTML with an element that shows it, and both parts are
/// marked. Returns the new message, or `None` when it has no subject, no
/// text part, or is no message.
pub(crate) fn with_legacy_display(raw: &[u8]) -> Option<Vec<u8>> {
    let msg = MessageParser::new().parse(raw)?;
    let subject = msg.subject()?.split_whitespace().collect::<Vec<_>>().join(" ");
    if subject.is_empty() {
        return None;
    }
    let mut replaced = Vec::new();
    for (part, kind) in text_parts(&msg) {
        let text = part_text(&part)?;
        let shown = match kind {
            TextKind::Plain => format!("Subject: {subject}\r\n\r\n{text}"),
            TextKind::Html => {
                let (before, after) = text.split_at(html_content_start(&text));
                let element = format!("<div class=\"{HTML_CLASS}\"><pre>Subject: {}</pre></div>", escaped(&subject));
                format!("{before}{element}{after}")
            }
        };
        replaced.push((part, text_entity(kind, &shown, true)));
    }
    with_parts_replaced(raw, replaced)
}

/// Whether a header of the message says that its real header is inside an
/// encryption: `hp="cipher"` on the outermost part, or on the one a
/// signature around it covers.
fn is_protected(msg: &Message<'_>) -> bool {
    let marked = |part: &MessagePart<'_>| {
        part.content_type().and_then(|kind| kind.attribute("hp")).is_some_and(|hp| hp.eq_ignore_ascii_case("cipher"))
    };
    let root = msg.root_part();
    marked(&root)
        || (root.is_content_type("multipart", "signed") && root.children().next().is_some_and(|part| marked(&part)))
}

/// Take the first lines off a text that starts with header fields.
///
/// Inputs: the kind of text and the text. Returns the plain text after its
/// first empty line, or the HTML without the first element of the class
/// the standard names; `None` when there is no such line or element.
fn without_shown_fields(kind: TextKind, text: &str) -> Option<String> {
    match kind {
        TextKind::Plain => {
            let mut at = 0;
            for line in text.split_inclusive('\n') {
                at += line.len();
                if line.trim_end_matches(['\r', '\n']).is_empty() {
                    return Some(text[at..].to_string());
                }
            }
            None
        }
        TextKind::Html => {
            let mut divs = tags(text).filter(|tag| tag.is("div"));
            let shown = divs.find(|tag| !tag.closes && tag.has_class(HTML_CLASS))?;
            let mut open = 1;
            let end = divs.find(|tag| {
                open = if tag.closes { open - 1 } else { open + 1 };
                open == 0
            })?;
            Some(format!("{}{}", &text[..shown.range.start], &text[end.range.end..]))
        }
    }
}

/// A decrypted message without the subject at the top of its text.
///
/// Inputs: the raw message, decrypted (the outer header over the content),
/// and its parsed form. Only marked parts of a message whose inner header
/// is the one to believe are changed. The result is for reading: a
/// signature is checked over the message as it was. Returns the new
/// message, or `None` when nothing changes.
pub(crate) fn without_legacy_display(raw: &[u8], msg: &Message<'_>) -> Option<Vec<u8>> {
    if !is_protected(msg) {
        return None;
    }
    let is_marked = |part: &MessagePart<'_>| {
        part.content_type().and_then(|kind| kind.attribute(MARK)).is_some_and(|value| value.trim() == "1")
    };
    let replaced = text_parts(msg)
        .into_iter()
        .filter(|(part, _)| is_marked(part))
        .filter_map(|(part, kind)| {
            let text = without_shown_fields(kind, &part_text(&part)?)?;
            Some((part, text_entity(kind, &text, false)))
        })
        .collect();
    with_parts_replaced(raw, replaced)
}
