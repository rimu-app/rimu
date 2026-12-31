//! Folding the earlier messages quoted inside a mail.
//!
//! A reply usually carries the whole conversation below the new text. With
//! [`Quotes::Fold`] each quoted message is wrapped in
//! `<details class="rimu-quote" data-rimu-level="N">`, closed, with a small
//! `<summary>` button the base stylesheet draws as three dots; `N` is 1 for
//! the message being answered, 2 for the one quoted inside it, and so on.
//! The app decides how many levels start open by adding `open` to the tags
//! of those levels ([`QUOTE_OPEN_PREFIX`], [`QUOTE_OPEN_SUFFIX`]); page
//! scripts are never needed, `<details>` opens and closes by itself. The
//! `data-rimu-level` attribute cannot come from a mail: the sanitizer drops
//! every `data-*` attribute.
//!
//! What counts as a quoted message (HTML):
//!
//! * Gmail: `div.gmail_quote` that holds its attribution line
//!   (`.gmail_attr`) or a `<blockquote>` as a child, and a bare
//!   `blockquote.gmail_quote`. The wrapper with neither is the sender's own
//!   text: a new mail written on top of an earlier one.
//! * Apple Mail and Thunderbird: `blockquote type="cite"`, with
//!   Thunderbird's `div.moz-cite-prefix` line before it.
//! * Outlook (Windows, Mac, web, mobile): the header block `From:`, then
//!   `Sent:` or `Date:`, then `Subject:` (also in German, French, Spanish,
//!   Portuguese, Italian, Dutch, Russian and the Scandinavian languages),
//!   from the block's first line (and the rule above it) to the end of the
//!   element that holds it, because Outlook does not wrap the quoted text.
//!   It may name any number of people; other text between its lines makes
//!   it the sender's own.
//! * Yahoo (`div.yahoo_quoted`), Proton (`.protonmail_quote`) and Outlook
//!   mobile (`#mail-editor-reference-message-container`).
//!
//! What is left alone: a forwarded message (the forwarded text is the mail;
//! known by "Forwarded message" before it, by no text of the sender's own
//! before it, or by [`Quotes::Fold`]'s `is_forward`), and a quote with text
//! after it (an answer written between or below the quoted lines). Quotes
//! inside a folded quote are always folded, one level deeper.
//!
//! Plain text: the `>` lines at the end of the mail with the "wrote:" line
//! before them, deeper `>>` runs inside them, and everything from an
//! `-----Original Message-----` line or an Outlook header block on.
//!
//! Like [`crate::images`], the HTML pass works on the sanitizer's output
//! (well-formed serializer HTML), so a small scanner that builds a tree of
//! byte ranges is enough.

use crate::document::escape_html;
use crate::images::{attributes_of, tag_end};
use crate::matches::{mark_plain_text, MatchFinder};

/// What the renderer does with quoted earlier messages.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Quotes {
    /// Leave the body as the sender wrote it.
    Keep,
    /// Wrap each quoted message in a closed `<details class="rimu-quote">`.
    Fold {
        /// The mail is a forward: its first quoted message is the forwarded
        /// one and stays as it is; the messages quoted inside it are folded.
        is_forward: bool,
    },
}

/// The start of a folded quote's opening tag, up to the level number.
pub const QUOTE_OPEN_PREFIX: &str = "<details class=\"rimu-quote\" data-rimu-level=\"";

/// The rest of a closed folded quote's opening markup, after the level
/// number: the end of the tag and the three-dot button.
pub const QUOTE_OPEN_SUFFIX: &str = "\"><summary class=\"rimu-quote-toggle\" title=\"Show Quoted Text\">\
<span></span><span></span><span></span></summary>";

/// As [`QUOTE_OPEN_SUFFIX`] for a quote that starts open.
pub const QUOTE_OPEN_SUFFIX_SHOWN: &str = "\" open><summary class=\"rimu-quote-toggle\" title=\"Hide Quoted Text\">\
<span></span><span></span><span></span></summary>";

/// The closing tag of a folded quote.
pub const QUOTE_CLOSE: &str = "</details>";

/// The marker of a search match in a rendered body.
const MATCH_MARK: &str = "class=\"rimu-match\"";

/// The most levels folded in one mail; deeper quotes stay inside the last.
const MAX_LEVELS: usize = 32;

/// Elements that never have a closing tag.
const VOID_ELEMENTS: &[&str] =
    &["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"];

/// What the folding does with a forwarded message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Forwards {
    /// It stays as it is, as part of the mail: for showing it.
    Leave,
    /// It is wrapped like a quote, with the level [`FORWARD_LEVEL`]: for
    /// copying the mail as Markdown, where a forward is written as a quote.
    /// What is folded is the same.
    Mark,
}

/// The level of a forwarded message under [`Forwards::Mark`].
pub(crate) const FORWARD_LEVEL: usize = 0;

/// Parents a `<details>` cannot be put into without the parser moving it.
const NO_DETAILS_PARENTS: &[&str] =
    &["table", "thead", "tbody", "tfoot", "tr", "colgroup", "ul", "ol", "dl", "select", "p", "svg"];

/// Elements a header block's start is never widened past.
const CLIMB_STOPS: &[&str] = &["td", "th", "li", "blockquote", "table", "thead", "tbody", "tfoot", "tr"];

/// "From" labels of an Outlook header block, lower-case, without the colon.
pub const FROM_LABELS: &[&str] = &["from", "von", "de", "da", "van", "от", "fra", "från", "od"];

/// "Sent" and "Date" labels, lower-case, without the colon.
pub const DATE_LABELS: &[&str] = &[
    "sent",
    "date",
    "gesendet",
    "datum",
    "envoyé",
    "enviado el",
    "enviado",
    "enviada em",
    "fecha",
    "data",
    "inviato",
    "verzonden",
    "отправлено",
    "дата",
    "sendt",
    "skickat",
];

/// "Subject" labels, lower-case, without the colon.
pub const SUBJECT_LABELS: &[&str] =
    &["subject", "betreff", "objet", "asunto", "assunto", "oggetto", "onderwerp", "тема", "emne", "ämne"];

/// "To" and "Cc" labels, lower-case, without the colon.
pub(crate) const RECIPIENT_LABELS: &[&str] = &[
    "to",
    "an",
    "à",
    "a",
    "para",
    "aan",
    "кому",
    "til",
    "till",
    "do",
    "cc",
    "bcc",
    "cci",
    "cco",
    "ccn",
    "kopie",
    "copie",
    "copia",
    "cópia",
    "kopi",
    "kopia",
    "копия",
    "dw",
];

/// Phrases that introduce a forwarded message, lower-case.
pub const FORWARD_PHRASES: &[&str] = &[
    "forwarded message",
    "weitergeleitete nachricht",
    "message transféré",
    "mensaje reenviado",
    "mensagem encaminhada",
    "messaggio inoltrato",
    "doorgestuurd bericht",
    "пересылаемое сообщение",
    "пересланное сообщение",
];

/// How many pieces of text after a "From" label may hold the other labels,
/// however they are laid out.
const HEADER_LOOKAHEAD: usize = 24;

/// How many lines after a plain-text "From" line may hold the other labels,
/// whatever the lines between them say.
const PLAIN_HEADER_LINES: usize = 6;

/// The most words of a name in a list of people.
const MAX_NAME_WORDS: usize = 6;

/// Elements that start a new line of text and end it.
pub(crate) const LINE_ELEMENTS: &[&str] = &[
    "address",
    "article",
    "blockquote",
    "center",
    "dd",
    "div",
    "dl",
    "dt",
    "footer",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "header",
    "li",
    "main",
    "ol",
    "p",
    "pre",
    "section",
    "table",
    "tr",
    "ul",
];

/// One node of the scanned body.
#[derive(Debug)]
struct Node {
    /// Lower-case element name; empty for text and for the root.
    name: String,
    /// The `class` attribute, lower-case (elements only).
    class: String,
    /// The `id` attribute (elements only).
    id: String,
    /// The `type` attribute, lower-case (elements only).
    kind: String,
    /// Index of the parent node; the root is its own parent.
    parent: usize,
    /// Where the node starts: its `<`, or the first byte of the text.
    start: usize,
    /// Just past the start tag (elements), or `start` (text).
    open_end: usize,
    /// Where the closing tag starts (elements), or `end` (text).
    close_start: usize,
    /// Just past the node.
    end: usize,
    /// Whether the node is text.
    is_text: bool,
    /// Whether a text node holds anything but white space.
    has_text: bool,
}

/// The body as a tree of byte ranges; node 0 is the root.
struct Tree<'a> {
    /// The sanitized body.
    body: &'a str,
    /// Every node in document order.
    nodes: Vec<Node>,
}

impl<'a> Tree<'a> {
    /// Scans a sanitized body.
    ///
    /// Input: the sanitizer's output. Comments and the text of `<style>` make
    /// no nodes; an element left open ends at the end of the body. Returns
    /// the tree.
    fn parse(body: &'a str) -> Tree<'a> {
        let root = Node {
            name: String::new(),
            class: String::new(),
            id: String::new(),
            kind: String::new(),
            parent: 0,
            start: 0,
            open_end: 0,
            close_start: body.len(),
            end: body.len(),
            is_text: false,
            has_text: false,
        };
        let mut nodes = vec![root];
        let mut stack: Vec<usize> = vec![0];
        let mut cursor = 0;
        while cursor < body.len() {
            let parent = *stack.last().unwrap_or(&0);
            let Some(offset) = body[cursor..].find('<') else {
                nodes.push(text_node(body, cursor, body.len(), parent));
                break;
            };
            let start = cursor + offset;
            if start > cursor {
                nodes.push(text_node(body, cursor, start, parent));
            }
            let rest = &body[start..];
            if rest.starts_with("<!--") {
                cursor = rest.find("-->").map_or(body.len(), |i| start + i + 3);
                continue;
            }
            let end = tag_end(body, start);
            if let Some(closing) = rest.strip_prefix("</") {
                let name = tag_name(closing);
                if let Some(depth) = stack.iter().rposition(|&i| i != 0 && nodes[i].name == name) {
                    for &open in &stack[depth + 1..] {
                        nodes[open].close_start = start;
                        nodes[open].end = start;
                    }
                    nodes[stack[depth]].close_start = start;
                    nodes[stack[depth]].end = end;
                    stack.truncate(depth);
                }
                cursor = end;
                continue;
            }
            let name = tag_name(&rest[1..]);
            if name.is_empty() {
                // A stray `<`: text.
                nodes.push(text_node(body, start, start + 1, parent));
                cursor = start + 1;
                continue;
            }
            let tag = &body[start..end];
            let mut node = Node {
                name: name.clone(),
                class: String::new(),
                id: String::new(),
                kind: String::new(),
                parent,
                start,
                open_end: end,
                close_start: body.len(),
                end: body.len(),
                is_text: false,
                has_text: false,
            };
            for attribute in attributes_of(tag) {
                match attribute.name.as_str() {
                    "class" => node.class = attribute.value.to_lowercase(),
                    "id" => node.id = attribute.value.clone(),
                    "type" => node.kind = attribute.value.to_lowercase(),
                    // Attribute names are an open set; the rest do not matter here.
                    _ => {}
                }
            }
            let index = nodes.len();
            if VOID_ELEMENTS.contains(&name.as_str()) || tag.ends_with("/>") {
                node.close_start = end;
                node.end = end;
                nodes.push(node);
                cursor = end;
            } else if name == "style" {
                let close = body[end..].to_ascii_lowercase().find("</style").map_or(body.len(), |i| end + i);
                node.close_start = close;
                node.end = tag_end(body, close);
                cursor = node.end;
                nodes.push(node);
            } else {
                nodes.push(node);
                stack.push(index);
                cursor = end;
            }
        }
        Tree { body, nodes }
    }

    /// Whether any text that is not white space lies in a byte range.
    ///
    /// Inputs: the range's start and end. Returns `true` for visible text.
    fn has_text(&self, from: usize, to: usize) -> bool {
        self.nodes.iter().any(|n| n.is_text && n.has_text && n.start >= from && n.end <= to)
    }

    /// The visible text of a text node, lower-case, entities decoded far
    /// enough to compare labels.
    ///
    /// Input: the node's index. Returns the trimmed text.
    fn label_text(&self, index: usize) -> String {
        let node = &self.nodes[index];
        normalize(&self.body[node.start..node.end])
    }

    /// The first visible text inside a node, lower-case.
    ///
    /// Input: the node's index. Returns the text, or an empty string.
    fn first_text_in(&self, index: usize) -> String {
        let node = &self.nodes[index];
        self.nodes
            .iter()
            .position(|n| n.is_text && n.has_text && n.start >= node.open_end && n.end <= node.close_start)
            .map(|i| self.label_text(i))
            .unwrap_or_default()
    }

    /// The last visible text that ends at or before a position, lower-case.
    ///
    /// Input: the position. Returns the text, or an empty string.
    fn last_text_before(&self, position: usize) -> String {
        self.nodes
            .iter()
            .rposition(|n| n.is_text && n.has_text && n.end <= position)
            .map(|i| self.label_text(i))
            .unwrap_or_default()
    }

    /// The element right before or after a node among its siblings, with
    /// only white space between them.
    ///
    /// Inputs: the node's index and the direction. Returns the sibling's
    /// index, or `None` when text or nothing lies that way.
    fn sibling_element(&self, index: usize, forward: bool) -> Option<usize> {
        let node = &self.nodes[index];
        let siblings = self.nodes.iter().enumerate().filter(|(i, n)| *i != 0 && n.parent == node.parent);
        let candidate = if forward {
            siblings.filter(|(_, n)| n.start >= node.end).find(|(_, n)| !n.is_text || n.has_text)
        } else {
            siblings.filter(|(_, n)| n.end <= node.start).rfind(|(_, n)| !n.is_text || n.has_text)
        };
        candidate.filter(|(_, n)| !n.is_text).map(|(i, _)| i)
    }

    /// Whether a Gmail `div.gmail_quote` holds a quoted message.
    ///
    /// Gmail writes the wrapper with an attribution line (`.gmail_attr`,
    /// "On … wrote:") and the quoted text in a `<blockquote>` as its
    /// children. A sender who writes a new mail on top of an earlier one and
    /// deletes both leaves the bare wrapper around their own text.
    ///
    /// Input: the wrapper's index. Returns `true` when one of its child
    /// elements is the attribution line or a `<blockquote>`.
    fn is_gmail_quote_wrapper(&self, index: usize) -> bool {
        self.nodes.iter().enumerate().any(|(i, n)| {
            i != 0 && n.parent == index && !n.is_text && (n.name == "blockquote" || has_class(&n.class, "gmail_attr"))
        })
    }

    /// Whether a `<details>` may be put directly inside a node.
    ///
    /// Input: the would-be parent's index. Returns `false` when it or one of
    /// its ancestors is a table part, a list, a paragraph or a drawing, where
    /// the parser would move or drop the element.
    fn accepts_details(&self, index: usize) -> bool {
        if NO_DETAILS_PARENTS.contains(&self.nodes[index].name.as_str()) {
            return false;
        }
        let mut at = index;
        while at != 0 {
            if matches!(self.nodes[at].name.as_str(), "p" | "svg" | "select") {
                return false;
            }
            at = self.nodes[at].parent;
        }
        true
    }
}

/// Makes a text node.
///
/// Inputs: the body, the text's byte range and its parent. Returns the node.
fn text_node(body: &str, start: usize, end: usize, parent: usize) -> Node {
    Node {
        name: String::new(),
        class: String::new(),
        id: String::new(),
        kind: String::new(),
        parent,
        start,
        open_end: start,
        close_start: end,
        end,
        is_text: true,
        has_text: !normalize(&body[start..end]).is_empty(),
    }
}

/// The lower-case name at the start of a tag's inside.
///
/// Input: the text after `<` or `</`. Returns the name, empty when the text
/// does not start with a letter.
fn tag_name(inside: &str) -> String {
    if !inside.starts_with(|c: char| c.is_ascii_alphabetic()) {
        return String::new();
    }
    inside
        .chars()
        .take_while(|c| !(c.is_ascii_whitespace() || *c == '>' || *c == '/'))
        .collect::<String>()
        .to_lowercase()
}

/// Text as a reader sees it, for comparing: common entities decoded,
/// no-break and zero-width spaces dropped, trimmed, lower-case.
///
/// Input: escaped or raw text. Returns the normalized text.
pub(crate) fn normalize(text: &str) -> String {
    text.replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
        .replace(['\u{a0}', '\u{200b}', '\u{feff}'], " ")
        .trim()
        .to_lowercase()
}

/// Whether text starts with one of the labels followed by a colon
/// (`From:`, `Envoyé :`).
///
/// Inputs: normalized text and the labels. Returns `true` on a match.
pub(crate) fn starts_with_label(text: &str, labels: &[&str]) -> bool {
    labels.iter().any(|label| text.strip_prefix(label).is_some_and(|rest| rest.trim_start().starts_with(':')))
}

/// Whether text names a forwarded message.
///
/// Input: normalized text. Returns `true` when it holds a forward phrase.
pub(crate) fn is_forward_phrase(text: &str) -> bool {
    FORWARD_PHRASES.iter().any(|phrase| text.contains(phrase))
}

/// Whether a class attribute holds a class.
///
/// Inputs: the lower-case attribute value and the class. Returns `true`
/// when the class is one of its words.
fn has_class(classes: &str, class: &str) -> bool {
    classes.split_ascii_whitespace().any(|c| c == class)
}

/// A quoted message found in the body: the bytes to wrap.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Span {
    /// Where the wrapper opens.
    start: usize,
    /// Where it closes.
    end: usize,
    /// Whether it is a forwarded message, not one that is answered.
    is_forward: bool,
}

/// The quoted messages marked by the mail program's own markup.
///
/// Input: the tree. Returns each one's span and the indexes of the elements
/// that hold them (a header block right at the start of one is the same
/// quote, not a deeper one). Forwarded messages are among the spans.
fn element_quotes(tree: &Tree<'_>) -> (Vec<Span>, Vec<usize>) {
    let mut spans = Vec::new();
    let mut holders = Vec::new();
    for (index, node) in tree.nodes.iter().enumerate().skip(1) {
        if node.is_text || !tree.accepts_details(node.parent) {
            continue;
        }
        let parent = &tree.nodes[node.parent];
        let is_gmail = has_class(&node.class, "gmail_quote")
            && (node.name == "div"
                || (node.name == "blockquote" && !(parent.name == "div" && has_class(&parent.class, "gmail_quote"))));
        let is_cite = node.name == "blockquote" && node.kind == "cite";
        let is_other = has_class(&node.class, "yahoo_quoted")
            || has_class(&node.class, "protonmail_quote")
            || node.id == "mail-editor-reference-message-container";
        let is_prefix = has_class(&node.class, "moz-cite-prefix");
        if is_prefix {
            if let Some(next) = tree.sibling_element(index, true).filter(|&i| tree.nodes[i].name == "blockquote") {
                spans.push(Span { start: node.start, end: tree.nodes[next].end, is_forward: false });
                holders.push(next);
            }
            continue;
        }
        if !(is_gmail || is_cite || is_other) {
            continue;
        }
        // Gmail's wrapper without its "wrote" line or quote bar is the sender's own text.
        if is_gmail && node.name == "div" && !is_other && !tree.is_gmail_quote_wrapper(index) {
            continue;
        }
        holders.push(index);
        let after_prefix = is_cite
            && tree.sibling_element(index, false).is_some_and(|i| has_class(&tree.nodes[i].class, "moz-cite-prefix"));
        let forwarded =
            is_forward_phrase(&tree.first_text_in(index)) || is_forward_phrase(&tree.last_text_before(node.start));
        if !after_prefix {
            spans.push(Span { start: node.start, end: node.end, is_forward: forwarded });
        }
    }
    (spans, holders)
}

/// For each piece of text, the line it is on and whether it is the first of
/// that line.
///
/// Inputs: the tree and the indexes of its visible text nodes, in order. A
/// line ends at a `<br>`, a rule and the edges of a block element
/// ([`LINE_ELEMENTS`]). Returns one entry per text node; lines without text
/// are not counted.
fn text_lines(tree: &Tree<'_>, texts: &[usize]) -> Vec<(usize, bool)> {
    let mut breaks: Vec<usize> = Vec::new();
    for node in tree.nodes.iter().skip(1).filter(|n| !n.is_text) {
        if matches!(node.name.as_str(), "br" | "hr") {
            breaks.push(node.start);
        } else if LINE_ELEMENTS.contains(&node.name.as_str()) {
            breaks.extend([node.start, node.close_start]);
        }
    }
    breaks.sort_unstable();
    let mut breaks = breaks.into_iter().peekable();
    let mut line = 0;
    texts
        .iter()
        .enumerate()
        .map(|(position, &text)| {
            let mut is_first = position == 0;
            while breaks.next_if(|&at| at <= tree.nodes[text].start).is_some() {
                is_first = true;
            }
            if is_first {
                line += 1;
            }
            (line, is_first)
        })
        .collect()
}

/// Whether lines are an Outlook header block, however many people it names.
///
/// Input: the lines from the "From" line on, normalized. A block has a "Date"
/// and a "Subject" line, and up to the later of the two nothing but them and
/// a "From" field that names one person ([`names_one_person`]) and "To" and
/// "Cc" fields that name any number ([`names_people`]). These can be wrapped
/// over any number of lines. Returns `false` for any other
/// text in between: it is the sender's own.
fn is_header_block(lines: impl Iterator<Item = impl AsRef<str>>) -> bool {
    // The field being read: its text, and whether it is the sender's.
    let mut people: Option<(String, bool)> = None;
    let (mut has_date, mut has_subject) = (false, false);
    for (index, line) in lines.enumerate() {
        let line = line.as_ref();
        if line.is_empty() {
            continue;
        }
        if index > 0 && starts_with_label(line, FROM_LABELS) {
            return false;
        }
        let is_date = starts_with_label(line, DATE_LABELS);
        let is_subject = starts_with_label(line, SUBJECT_LABELS);
        if index == 0 || is_date || is_subject || starts_with_label(line, RECIPIENT_LABELS) {
            if people.take().is_some_and(|(field, is_from)| {
                !(if is_from { names_one_person(&field) } else { names_people(&field) })
            }) {
                return false;
            }
            has_date |= is_date;
            has_subject |= is_subject;
            if has_date && has_subject {
                return true;
            }
            if !is_date && !is_subject {
                people = line.split_once(':').map(|(_, field)| (field.to_string(), index == 0));
            }
        } else if let Some((field, _)) = &mut people {
            field.push(' ');
            field.push_str(line);
        } else {
            return false;
        }
    }
    false
}

/// Whether the text of a "From" field is one person.
///
/// Input: the text after the label, its lines joined. The name can be
/// written with a comma ("Berg, Anna").
fn names_one_person(field: &str) -> bool {
    let parts: Vec<&str> = field.trim().trim_end_matches([',', ';']).split([',', ';']).collect();
    parts.len() <= 2
        && !field.trim_end_matches(';').contains(';')
        && parts.iter().filter(|part| part.contains('@')).count() <= 1
        && parts.iter().all(|part| is_person(part))
}

/// Whether the text of a "To" or "Cc" field is a list of people.
///
/// Input: the text after the label, its lines joined. More than one person
/// is a list only when at least half of the entries have an address: other
/// things are listed with commas and semicolons too.
fn names_people(field: &str) -> bool {
    let separator = if field.contains(';') { ';' } else { ',' };
    let entries: Vec<&str> = field.split(separator).filter(|entry| !entry.trim().is_empty()).collect();
    let with_address = entries.iter().filter(|entry| entry.contains('@')).count();
    names_one_person(field)
        || (2 * with_address >= entries.len() && entries.iter().all(|entry| entry.split(',').all(is_person)))
}

/// Whether an entry of a list of people is a name, an address or both.
///
/// Input: the entry. What is in `<…>`, `[…]` or `(…)` goes with the name. An
/// address outside of them is the whole entry, so a sentence with an address
/// is none.
fn is_person(entry: &str) -> bool {
    let mut depth = 0_usize;
    let name: String = entry
        .chars()
        .filter(|c| {
            match c {
                '<' | '[' | '(' => depth += 1,
                '>' | ']' | ')' => {
                    depth = depth.saturating_sub(1);
                    return false;
                }
                _ => {}
            }
            depth == 0
        })
        .collect();
    let words = name.split_whitespace().count();
    words <= if name.contains('@') { 1 } else { MAX_NAME_WORDS }
}

/// The pieces of text that start an Outlook header block.
///
/// Inputs: the tree and the indexes of its visible text nodes, in order. A
/// block is a "From" label with a "Date" and a "Subject" label within
/// [`HEADER_LOOKAHEAD`] pieces of text after it, or lines that are nothing
/// but such a block ([`is_header_block`]). Returns positions in `texts`, in
/// order.
fn header_starts(tree: &Tree<'_>, texts: &[usize]) -> Vec<usize> {
    let places = text_lines(tree, texts);
    let mut raw: Vec<String> = Vec::new();
    for (&text, &(_, is_first)) in texts.iter().zip(&places) {
        if is_first {
            raw.push(String::new());
        }
        if let Some(line) = raw.last_mut() {
            line.push_str(&tree.body[tree.nodes[text].start..tree.nodes[text].end]);
        }
    }
    let lines: Vec<String> = raw.iter().map(|line| normalize(line)).collect();
    let labels: Vec<String> = texts.iter().map(|&text| tree.label_text(text)).collect();
    let starts_block = |position: usize| {
        if !starts_with_label(&labels[position], FROM_LABELS) {
            return false;
        }
        let following = &labels[position + 1..texts.len().min(position + 1 + HEADER_LOOKAHEAD)];
        let has = |wanted: &[&str]| following.iter().any(|text| starts_with_label(text, wanted));
        let (line, is_first) = places[position];
        (has(DATE_LABELS) && has(SUBJECT_LABELS)) || (is_first && is_header_block(lines[line - 1..].iter()))
    };
    (0..texts.len()).filter(|&position| starts_block(position)).collect()
}

/// The quoted messages that start with an Outlook header block.
///
/// Inputs: the tree and the elements that already hold a quote. Each block
/// runs from its first line (widened to the element that starts with it,
/// and to a rule right above) to the end of the element holding it.
/// A block after a forward phrase is a forwarded message, which starts with
/// that phrase. Returns the spans.
fn header_quotes(tree: &Tree<'_>, holders: &[usize]) -> Vec<Span> {
    let texts: Vec<usize> =
        tree.nodes.iter().enumerate().filter(|(_, n)| n.is_text && n.has_text).map(|(i, _)| i).collect();
    let mut spans = Vec::new();
    for position in header_starts(tree, &texts) {
        let is_forward = position > 0 && is_forward_phrase(&tree.label_text(texts[position - 1]));
        let mut at = if is_forward { texts[position - 1] } else { texts[position] };
        loop {
            let parent = tree.nodes[at].parent;
            if parent == 0
                || CLIMB_STOPS.contains(&tree.nodes[at].name.as_str())
                || holders.contains(&at)
                || tree.has_text(tree.nodes[parent].open_end, tree.nodes[at].start)
            {
                break;
            }
            at = parent;
        }
        let parent = tree.nodes[at].parent;
        // The quote's own element already starts here: the same message.
        let mut holder = parent;
        let mut duplicate = holders.contains(&at);
        while holder != 0 && !duplicate {
            if holders.contains(&holder) || tree.nodes[holder].name == "blockquote" {
                duplicate = !tree.has_text(tree.nodes[holder].open_end, tree.nodes[at].start);
                break;
            }
            holder = tree.nodes[holder].parent;
        }
        if duplicate || !tree.accepts_details(parent) {
            continue;
        }
        let start = tree
            .sibling_element(at, false)
            .filter(|&i| tree.nodes[i].name == "hr")
            .map_or(tree.nodes[at].start, |i| tree.nodes[i].start);
        spans.push(Span { start, end: tree.nodes[parent].close_start, is_forward });
    }
    spans
}

/// Folds the quoted messages of a sanitized HTML body.
///
/// Inputs: the sanitizer's output (search matches may already be marked)
/// and whether the mail is a forward. Each quoted message is wrapped in
/// `<details class="rimu-quote" data-rimu-level="N">` with the three-dot
/// `<summary>`; a quote holding a search match starts open. Nothing else in
/// the body changes. Returns the body.
pub(crate) fn fold_html(body: &str, is_forward: bool) -> String {
    fold_html_with(body, is_forward, Forwards::Leave)
}

/// The quoted messages of an HTML body that are folded.
struct Folding {
    /// Each one's bytes and level, in document order, an outer one first.
    quotes: Vec<(Span, usize)>,
    /// The forwarded message, which is not folded.
    forward: Option<Span>,
}

/// Finds what is folded in a sanitized HTML body.
///
/// Inputs: as [`fold_html`]. Returns the quotes and the first forwarded
/// message that is no part of one.
fn folding(body: &str, is_forward: bool) -> Folding {
    let tree = Tree::parse(body);
    let (mut spans, holders) = element_quotes(&tree);
    spans.extend(header_quotes(&tree, &holders));
    spans.retain(|s| s.start < s.end);
    let (mut forwards, mut spans): (Vec<Span>, Vec<Span>) = spans.into_iter().partition(|s| s.is_forward);
    spans.sort_by(|a, b| a.start.cmp(&b.start).then(b.end.cmp(&a.end)));
    spans.dedup_by_key(|s| s.start);

    let mut quotes: Vec<(Span, usize)> = Vec::new();
    let mut open: Vec<Span> = Vec::new();
    let mut forward_left = is_forward;
    for (index, span) in spans.into_iter().enumerate() {
        while open.last().is_some_and(|top| top.end <= span.start) {
            open.pop();
        }
        if open.last().is_some_and(|top| span.end > top.end) || open.len() >= MAX_LEVELS {
            continue;
        }
        if is_forward && index == 0 {
            forwards.push(span);
        }
        if open.is_empty() {
            // No words of the sender's own before it: a forward. Text after it: an answer below.
            if !tree.has_text(0, span.start) || tree.has_text(span.end, body.len()) {
                continue;
            }
            if forward_left {
                forward_left = false;
                continue;
            }
        }
        open.push(span);
        quotes.push((span, open.len()));
    }
    let holds_or_misses = |forward: &Span, quote: &Span| {
        quote.end <= forward.start
            || quote.start >= forward.end
            || (quote.start > forward.start && quote.end <= forward.end)
    };
    forwards.retain(|forward| quotes.iter().all(|(quote, _)| holds_or_misses(forward, quote)));
    let forward = forwards.into_iter().min_by(|a, b| a.start.cmp(&b.start).then(b.end.cmp(&a.end)));
    Folding { quotes, forward }
}

/// [`fold_html`] with a choice of what happens to a forwarded message.
///
/// Inputs: as [`fold_html`], and the choice. Returns the body.
pub(crate) fn fold_html_with(body: &str, is_forward: bool, forwards: Forwards) -> String {
    let Folding { quotes: mut kept, forward } = folding(body, is_forward);
    match forwards {
        Forwards::Leave => {}
        Forwards::Mark => kept.extend(forward.map(|span| (span, FORWARD_LEVEL))),
    }
    if kept.is_empty() {
        return body.to_string();
    }
    kept.sort_by(|(a, _), (b, _)| a.start.cmp(&b.start).then(b.end.cmp(&a.end)));

    // Closing tags first at a shared position, inner before outer; then opening tags, outer first.
    let mut inserts: Vec<(usize, u8, usize, String)> = Vec::new();
    for (order, (span, level)) in kept.iter().enumerate() {
        let shown = body[span.start..span.end].contains(MATCH_MARK);
        inserts.push((span.start, 1, order, opening(*level, shown)));
        inserts.push((span.end, 0, usize::MAX - order, QUOTE_CLOSE.to_string()));
    }
    inserts.sort_by_key(|insert| (insert.0, insert.1, insert.2));
    let mut out = String::with_capacity(body.len() + inserts.len() * 160);
    let mut cursor = 0;
    for (position, _, _, text) in &inserts {
        out.push_str(&body[cursor..*position]);
        out.push_str(text);
        cursor = *position;
    }
    out.push_str(&body[cursor..]);
    out
}

/// The opening markup of a folded quote.
///
/// Inputs: the level (1 is the message being answered) and whether the
/// quote starts open. Returns the `<details>` tag and its `<summary>`.
fn opening(level: usize, shown: bool) -> String {
    let suffix = if shown { QUOTE_OPEN_SUFFIX_SHOWN } else { QUOTE_OPEN_SUFFIX };
    format!("{QUOTE_OPEN_PREFIX}{level}{suffix}")
}

/// One line of a plain-text body.
struct Line<'a> {
    /// Where the line starts in the text.
    start: usize,
    /// How many `>` quote marks it starts with.
    depth: usize,
    /// The line without its quote marks, trimmed.
    text: &'a str,
}

/// Takes the `>` quote marks off a line of plain text.
///
/// Input: the line. Returns how many it starts with and the text after them.
pub(crate) fn without_marks(line: &str) -> (usize, &str) {
    let mut rest = line;
    let mut depth = 0;
    while let Some(after) = rest.strip_prefix(' ').unwrap_or(rest).strip_prefix('>') {
        depth += 1;
        rest = after;
    }
    (depth, rest)
}

/// Splits plain text into lines with their quote depth.
///
/// Input: the body. Returns the lines in order.
fn plain_lines(text: &str) -> Vec<Line<'_>> {
    let mut lines = Vec::new();
    let mut start = 0;
    for raw in text.split_inclusive('\n') {
        let (depth, text) = without_marks(raw.trim_end_matches(['\n', '\r']));
        lines.push(Line { start, depth, text: text.trim() });
        start += raw.len();
    }
    lines
}

/// Whether a plain-text line starts an Outlook quote: an "Original
/// Message" rule, or a `From:` line with `Sent:`/`Date:` and `Subject:`
/// lines in the next [`PLAIN_HEADER_LINES`] lines or in one header block with
/// it ([`is_header_block`]).
///
/// Inputs: the lines and the line's index. Returns `true` for a start that
/// is not a forward.
fn plain_header_at(lines: &[Line<'_>], index: usize) -> bool {
    let text = lines[index].text.to_lowercase();
    let dashes = text.starts_with("--") && text.ends_with("--");
    if dashes && (text.contains("original message") || text.contains("ursprüngliche nachricht")) {
        return true;
    }
    if !starts_with_label(&text, FROM_LABELS) {
        return false;
    }
    let below: Vec<String> =
        lines[index + 1..].iter().take(PLAIN_HEADER_LINES).map(|l| l.text.to_lowercase()).collect();
    let has = |wanted: &[&str]| below.iter().any(|text| starts_with_label(text, wanted));
    let complete = (has(DATE_LABELS) && has(SUBJECT_LABELS))
        || is_header_block(lines[index..].iter().map(|l| l.text.to_lowercase()));
    let forwarded = lines[..index]
        .iter()
        .rev()
        .find(|l| !l.text.is_empty())
        .is_some_and(|l| is_forward_phrase(&l.text.to_lowercase()));
    complete && !forwarded
}

/// Where the run of quoted lines at the end of a plain text starts.
///
/// Inputs: the lines, the first line the run may start at and the least
/// quote depth of its lines. The run reaches the end of the text (blank
/// lines aside) and takes the "… wrote:" line before it, one level up.
/// Returns the index of its first line, or `None` when the text does not
/// end in such a run.
fn plain_trailing_run(lines: &[Line<'_>], from: usize, depth: usize) -> Option<usize> {
    let mut first = None;
    for index in (from..lines.len()).rev() {
        let line = &lines[index];
        if line.depth >= depth {
            first = Some(index);
        } else if !(line.text.is_empty() && line.depth + 1 >= depth) {
            break;
        }
    }
    let mut first = first?;
    let outer = |index: usize| lines[index].depth + 1 == depth && !lines[index].text.is_empty();
    let mut before = first.checked_sub(1).filter(|&i| i >= from)?;
    if lines[before].text.is_empty() && lines[before].depth + 1 == depth {
        before = before.checked_sub(1).filter(|&i| i >= from)?;
    }
    if outer(before) && lines[before].text.ends_with(':') {
        first = before;
        if let Some(above) = before.checked_sub(1).filter(|&i| i >= from) {
            if outer(above) && lines[above].text.starts_with("On ") && !lines[before].text.starts_with("On ") {
                first = above;
            }
        }
        return Some(first);
    }
    Some(first).filter(|&i| i > from || from == 0)
}

/// The quoted messages of a plain text that are folded.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct PlainFolding {
    /// Where each starts, in order: it runs to the end of the text, with the
    /// next ones inside it.
    pub(crate) quotes: Vec<usize>,
    /// Where a forwarded message starts, which is not folded. It stands
    /// before the quotes and also runs to the end.
    pub(crate) forward: Option<usize>,
}

/// The line a forwarded message starts at, by its "Forwarded message" rule.
///
/// Input: the lines. Returns the first unquoted line with a forward phrase
/// that has a "From" line right below it, blank lines aside.
fn plain_forward_line(lines: &[Line<'_>]) -> Option<usize> {
    (0..lines.len()).find(|&index| {
        let below = lines[index + 1..].iter().find(|line| !line.text.is_empty());
        lines[index].depth == 0
            && is_forward_phrase(&lines[index].text.to_lowercase())
            && below.is_some_and(|line| starts_with_label(&line.text.to_lowercase(), FROM_LABELS))
    })
}

/// Finds what is folded in a plain text.
///
/// Inputs: the text and whether the mail is a forward. Returns the quotes
/// and the forwarded message.
pub(crate) fn plain_folding(text: &str, is_forward: bool) -> PlainFolding {
    let lines = plain_lines(text);
    let mut quotes: Vec<usize> = Vec::new();
    let mut forward = plain_forward_line(&lines).map(|line| lines[line].start);
    let mut from = 0;
    let mut depth = 0;
    let mut forward_left = is_forward;
    while quotes.len() < MAX_LEVELS && from < lines.len() {
        let header = (from..lines.len()).find(|&i| plain_header_at(&lines, i));
        let run = plain_trailing_run(&lines, from, depth + 1);
        let (line, by_run) = match (header, run) {
            (Some(h), Some(r)) if r <= h => (r, true),
            (Some(h), _) => (h, false),
            (None, Some(r)) => (r, true),
            (None, None) => break,
        };
        if by_run {
            depth += 1;
        } else {
            depth = depth.max(lines[line].depth);
        }
        from = line + 1;
        if !by_run {
            // An "Original Message" rule and the header block under it are one start.
            let below = (from..lines.len()).find(|&i| !lines[i].text.is_empty());
            if let Some(below) = below.filter(|&i| {
                !starts_with_label(&lines[line].text.to_lowercase(), FROM_LABELS) && plain_header_at(&lines, i)
            }) {
                from = below + 1;
            }
        }
        if quotes.is_empty() {
            let own_words = lines[..line].iter().any(|l| !l.text.is_empty());
            if forward_left {
                forward = Some(forward.map_or(lines[line].start, |start| start.min(lines[line].start)));
            }
            if !own_words {
                continue;
            }
            if forward_left {
                forward_left = false;
                continue;
            }
        }
        quotes.push(lines[line].start);
    }
    let forward = forward.filter(|start| quotes.first().is_none_or(|first| start < first));
    PlainFolding { quotes, forward }
}

/// Escapes a plain-text body and folds its quoted messages.
///
/// Inputs: the decoded body, the search-match finder (`None` marks nothing)
/// and whether the mail is a forward. Returns escaped HTML text, each
/// quoted message inside `<details class="rimu-quote">` up to the end of
/// the text; a quote holding a search match starts open.
pub(crate) fn fold_plain(text: &str, matches: Option<&MatchFinder<'_>>, is_forward: bool) -> String {
    let escape = |piece: &str| match matches {
        Some(find) => mark_plain_text(piece, find),
        None => escape_html(piece),
    };
    let starts = plain_folding(text, is_forward).quotes;
    if starts.is_empty() {
        return escape(text);
    }
    let mut pieces: Vec<String> = Vec::with_capacity(starts.len() + 1);
    let mut cursor = 0;
    for &start in &starts {
        pieces.push(escape(&text[cursor..start]));
        cursor = start;
    }
    pieces.push(escape(&text[cursor..]));
    let mut out = pieces[0].clone();
    for level in 1..pieces.len() {
        let shown = pieces[level..].iter().any(|piece| piece.contains(MATCH_MARK));
        out.push_str(&opening(level, shown));
        out.push_str(&pieces[level]);
    }
    for _ in &starts {
        out.push_str(QUOTE_CLOSE);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The levels of the folded quotes in a body, in order.
    fn levels(html: &str) -> Vec<u32> {
        html.match_indices(QUOTE_OPEN_PREFIX)
            .map(|(i, m)| html[i + m.len()..].chars().take_while(char::is_ascii_digit).collect::<String>())
            .map(|digits| digits.parse().expect("a level"))
            .collect()
    }

    #[test]
    fn tree_scans_elements_text_voids_and_style() {
        let body = "<style>p>a{}</style><div class=\"A b\" id=\"X\">one<br><p>two</p></div>&nbsp;";
        let tree = Tree::parse(body);
        let names: Vec<&str> = tree.nodes.iter().map(|n| n.name.as_str()).collect();
        assert_eq!(names, ["", "style", "div", "", "br", "p", "", ""]);
        let div = &tree.nodes[2];
        assert_eq!((div.class.as_str(), div.id.as_str()), ("a b", "X"));
        assert_eq!(&body[div.start..div.end], "<div class=\"A b\" id=\"X\">one<br><p>two</p></div>");
        assert_eq!(&body[div.open_end..div.close_start], "one<br><p>two</p>");
        assert!(!tree.nodes[7].has_text, "a no-break space is not text");
        assert!(tree.has_text(0, body.len()));
        assert!(!tree.has_text(div.end, body.len()));
    }

    #[test]
    fn unterminated_markup_does_not_panic() {
        for body in ["<p", "<div><blockquote type=\"cite\">x", "</div>", "<", "a<b", "<style>x", "<!-- x"] {
            let _ = fold_html(body, false);
        }
    }

    #[test]
    fn a_quote_without_own_words_before_it_is_a_forward() {
        let body = "<div class=\"gmail_quote\">On Monday A wrote:<blockquote>old</blockquote></div>";
        assert_eq!(fold_html(body, false), body);
        let folded = fold_html(&format!("<div>new</div>{body}"), false);
        assert_eq!(levels(&folded), [1]);
    }

    #[test]
    fn a_header_block_in_a_table_row_is_left_alone() {
        let body = "<table><tbody><tr><td>new</td><td><b>From:</b> a<br><b>Sent:</b> b<br><b>Subject:</b> c<br>old</td></tr></tbody></table>";
        assert_eq!(fold_html(body, false), body);
    }

    #[test]
    fn a_header_block_inside_a_paragraph_is_left_alone() {
        let body = "<p>new<br>From: a<br>Sent: b<br>Subject: c<br>old</p>";
        assert_eq!(fold_html(body, false), body);
    }

    #[test]
    fn text_lines_break_at_blocks_and_br_only() {
        let body = "<div>a <b>b</b><br>c</div>d<p>e<a href=\"x\">f</a></p>";
        let tree = Tree::parse(body);
        let texts: Vec<usize> = (1..tree.nodes.len()).filter(|&i| tree.nodes[i].has_text).collect();
        let lines = text_lines(&tree, &texts);
        assert_eq!(lines, [(1, true), (1, false), (2, true), (3, true), (4, true), (4, false)]);
    }

    #[test]
    fn a_list_of_people_is_told_from_a_sentence() {
        for people in [
            "",
            " kofi@fair.example",
            " berg, anna",
            " anna berg (harbor legal, sales) <anna@fair.example>; 'bob smith'",
            " berg, anna <anna@fair.example>, smith, bob <bob@fair.example>",
            " \"berg, anna\" <anna@fair.example<mailto:anna@fair.example>>, bob [mailto:bob@fair.example]",
            " anna@fair.example <anna@fair.example>; bob@fair.example;",
        ] {
            assert!(names_people(people), "{people}");
        }
        for text in [
            " route 1, route 2, route 3",
            " route 1; route 2",
            " route 1; route 2; route 3 <three@fair.example>",
            " for route 1, email one@fair.example with questions.",
            " bob@fair.example; please bring your route map to the meeting",
        ] {
            assert!(!names_people(text), "{text}");
        }
    }

    #[test]
    fn a_header_block_ends_at_text_of_another_kind() {
        let block = ["from: kofi", "sent: monday", "to: anna <a@fair.example>;", "bob <b@fair.example>", "subject: x"];
        assert!(is_header_block(block.iter()));
        assert!(is_header_block(["from: kofi", "", "subject: x", "date: monday"].iter()));
        assert!(!is_header_block(block[..4].iter()), "no subject");
        let two_senders =
            ["from: kofi", "anna <a@fair.example>;", "bob <b@fair.example>", "sent: monday", "subject: x"];
        assert!(!is_header_block(two_senders.iter()));
        assert!(!is_header_block(["from: kofi", "sent: monday", "see you there", "subject: x"].iter()));
        assert!(!is_header_block(["from: kofi", "sent: monday", "from: anna", "subject: x"].iter()));
    }

    #[test]
    fn plain_lines_know_their_depth() {
        let lines = plain_lines("a\n> b\n>> c\n> > d\n>\n");
        let seen: Vec<(usize, &str)> = lines.iter().map(|l| (l.depth, l.text)).collect();
        assert_eq!(seen, [(0, "a"), (1, "b"), (2, "c"), (2, "d"), (1, "")]);
    }
}
