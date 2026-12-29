//! Received mail as Markdown for the clipboard.
//!
//! [`CopiedText`] reads a mail once; [`CopiedText::to_markdown`] writes it
//! next to the other messages of its conversation:
//!
//! * HTML is sanitized, loses its trackers and is simplified as for the
//!   simplified view ([`crate::simplify`]), which drops what the sender hid
//!   and tables that only lay the mail out. What the sender's styles say
//!   about the text itself is kept as classes first.
//! * Quoted earlier messages are found by the folding ([`crate::quotes`]).
//!   One that another message of the conversation has is left out
//!   ([`crate::quoted_text`]); any other stays, as a quote. So does one with
//!   answers between its lines, and a forwarded message.
//! * A translation comes last, when the quotes are settled on the text as it
//!   was written.
//! * [`crate::draft_markdown`] and [`crate::plain_markdown`] write what is
//!   left.

use crate::draft_markdown::{
    nodes_to_markdown, unescape, CopyRules, INDENTED_CLASS, ITALIC_CLASS, PLAIN_CLASS, PRE_CLASS, STRUCK_CLASS,
};
use crate::plain_markdown::{plain_to_markdown, QuotedLine};
use crate::quoted_text::{introduction, is_in_conversation, shows_address, OwnText};
use crate::quotes::{fold_html_with, plain_quotes, without_marks, Forwards, FORWARD_LEVEL, LINE_ELEMENTS};
use crate::sanitize::sanitize_for_sending;
use crate::simplify::{declarations, parse, simplify, write_nodes, Element, Node};
use crate::trackers::TrackerList;
use crate::translate::{translate_body, translate_plain_text, FragmentTranslator};

/// The attribute the folding writes a quote's level in.
const LEVEL: &str = "data-rimu-level";

/// How a mail is written; see [`CopiedText::to_markdown`].
pub struct CopyOptions<'a> {
    /// How many levels the headings in the mail go down, so that they stay
    /// below the heading above it (6 is the lowest).
    pub heading_shift: usize,
    /// The file name of an inline image, by its content id.
    pub image_name: &'a dyn Fn(&str) -> Option<String>,
    /// Translates the text; `None` keeps the original.
    pub translate: Option<&'a FragmentTranslator<'a>>,
}

/// A mail read for copying.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedText {
    /// The body with its quotes found.
    body: Body,
    /// What the mail says itself, for the quotes of the others.
    own: OwnText,
}

/// The body of a mail with its quotes found.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Body {
    /// An HTML body: folded quotes are `<details>` elements.
    Html(Vec<Node>),
    /// A plain text: the sender's own part, then the quotes, each inside the
    /// one before it.
    Plain(Vec<PlainPart>),
}

/// A part of a plain-text mail.
#[derive(Debug, Clone, PartialEq, Eq)]
struct PlainPart {
    /// Its lines, up to the next part.
    lines: Vec<QuotedLine>,
    /// Whether it is, or is part of, a forwarded message: it always stays.
    is_forward: bool,
}

impl CopiedText {
    /// Reads an HTML mail.
    ///
    /// Inputs: the body as sent, the known trackers, and whether the subject
    /// says it is a forward.
    pub fn from_html(html: &str, trackers: &TrackerList, is_forward: bool) -> CopiedText {
        let clean = sanitize_for_sending(html, trackers).html;
        let (nodes, css) = parse(&clean);
        let mut styled = format!("<style>{css}</style>");
        write_nodes(&keep_text_styles(nodes), &mut styled);
        let folded = fold_html_with(&simplify(&styled), is_forward, Forwards::Mark);
        let (nodes, _) = parse(&folded);
        let own = Lines::of(&nodes);
        let pictures = own.pictures;
        CopiedText { own: OwnText::new(&own.done(), pictures), body: Body::Html(nodes) }
    }

    /// Reads a plain-text mail.
    ///
    /// Inputs: the decoded text, and whether the subject says it is a forward.
    pub fn from_plain_text(text: &str, is_forward: bool) -> CopiedText {
        let mut parts: Vec<PlainPart> = Vec::new();
        let mut start = 0;
        let mut is_part_of_forward = false;
        let quotes = plain_quotes(text, is_forward, Forwards::Mark);
        let ends = quotes.iter().map(|quote| (quote.start, quote.is_forward)).chain([(text.len(), false)]);
        for (end, next_is_forward) in ends {
            let lines = text[start..end].lines().map(quoted_line).collect();
            parts.push(PlainPart { lines, is_forward: is_part_of_forward });
            start = end;
            is_part_of_forward = next_is_forward;
        }
        let own: Vec<String> = parts
            .iter()
            .enumerate()
            .filter(|(index, part)| *index == 0 || part.is_forward)
            .flat_map(|(_, part)| compared_texts(&part.lines, None).0)
            .collect();
        CopiedText { own: OwnText::new(&own, 0), body: Body::Plain(parts) }
    }

    /// Writes the mail as Markdown.
    ///
    /// Inputs: the other messages of the conversation, and the options.
    /// Returns the text to stand after a list of header lines, without blank
    /// lines around it.
    pub fn to_markdown(&self, others: &[&CopiedText], options: &CopyOptions<'_>) -> String {
        let others: Vec<&OwnText> = others.iter().map(|other| &other.own).collect();
        let markdown = match &self.body {
            Body::Html(nodes) => {
                let settled = settled(nodes, has_open_quote(nodes), &others);
                let translated = options.translate.map(|translate| {
                    let mut body = String::new();
                    write_nodes(&settled, &mut body);
                    parse(&translate_body(&body, translate)).0
                });
                let rules = CopyRules { heading_shift: options.heading_shift, image_name: options.image_name };
                nodes_to_markdown(translated.as_ref().unwrap_or(&settled), &rules)
            }
            Body::Plain(parts) => {
                let lines = settled_lines(parts, &others);
                let translated = options.translate.map(|translate| {
                    let text: Vec<String> =
                        lines.iter().map(|line| format!("{}{}", "> ".repeat(line.depth), line.text)).collect();
                    translate_plain_text(&text.join("\n"), translate).lines().map(quoted_line).collect::<Vec<_>>()
                });
                plain_to_markdown(translated.as_ref().unwrap_or(&lines))
            }
        };
        apart_from_list(&markdown)
    }
}

/// A line of plain text with its quote marks counted and taken off.
fn quoted_line(line: &str) -> QuotedLine {
    let (depth, text) = without_marks(line);
    let text = if depth > 0 { text.strip_prefix(' ').unwrap_or(text) } else { text };
    QuotedLine { depth, text: text.to_string() }
}

/// Writes what an element's own style says about its text into its classes,
/// which outlive the sender's styles, and an empty line as a line break,
/// since blocks with nothing to show do not outlive them.
///
/// Input: the sanitized nodes. Returns them with the classes that
/// [`crate::draft_markdown`] reads.
fn keep_text_styles(nodes: Vec<Node>) -> Vec<Node> {
    let mut nodes = nodes;
    for node in &mut nodes {
        let Node::Element(element) = node else {
            continue;
        };
        if let Some(space) = only_space(element) {
            // Simplifying drops an element that shows nothing.
            *node = Node::Text(space);
            continue;
        }
        let styles = element.attribute("style").map(declarations).unwrap_or_default();
        if is_empty_line(element) && !styles.iter().any(|(property, _)| property == "display") {
            *node = Node::Element(Element { name: "br".to_string(), ..Element::default() });
            continue;
        }
        let keeps_space = styles.iter().any(|(property, value)| property == "white-space" && is_preformatted(value));
        if keeps_space && element.name == "div" && is_indented_text(&element.children) {
            element.add_class(INDENTED_CLASS);
        }
        element.children = keep_text_styles(std::mem::take(&mut element.children));
        for (property, value) in styles {
            if property == "white-space" && value == "pre-line" {
                without_indentation(&mut element.children);
            }
            let class = match property.as_str() {
                "font-style" if value.starts_with("italic") || value.starts_with("oblique") => ITALIC_CLASS,
                "text-decoration" | "text-decoration-line" if value.contains("line-through") => STRUCK_CLASS,
                "font-weight" if value == "normal" || value.parse::<u32>().is_ok_and(|weight| weight < 600) => {
                    PLAIN_CLASS
                }
                "white-space" if is_preformatted(value.as_str()) || value == "pre-line" => PRE_CLASS,
                // Other properties say nothing about the text itself.
                _ => continue,
            };
            element.add_class(class);
        }
    }
    nodes
}

/// The white space in an inline element that holds nothing else, as code
/// colouring puts around the indentation of a line.
fn only_space(element: &Element) -> Option<String> {
    let is_inline = matches!(element.name.as_str(), "span" | "font" | "b" | "strong" | "i" | "em");
    match element.children.as_slice() {
        [Node::Text(text)] if is_inline && !text.is_empty() && unescape(text).trim().is_empty() => Some(text.clone()),
        _ => None,
    }
}

/// Takes the spaces off the start of the lines of text among nodes, which
/// `white-space: pre-line` does not show.
fn without_indentation(nodes: &mut [Node]) {
    for node in nodes {
        if let Node::Text(text) = node {
            let mut lines = text.split('\n');
            let first = lines.next().unwrap_or_default().to_string();
            *text = lines.fold(first, |text, line| text + "\n" + line.trim_start_matches([' ', '\t']));
        }
    }
}

/// Whether a value of `white-space` keeps line breaks and spaces.
fn is_preformatted(value: &str) -> bool {
    matches!(value, "pre" | "pre-wrap" | "break-spaces")
}

/// Whether nodes are nothing but text with indented lines, such as a piece of
/// code: the block is then written as one where that loses nothing.
fn is_indented_text(nodes: &[Node]) -> bool {
    let is_plain = nodes.iter().all(|node| match node {
        Node::Text(_) => true,
        Node::Placeholder(_) => false,
        Node::Element(element) => element.name == "br",
    });
    let text: String = nodes
        .iter()
        .map(|node| match node {
            Node::Text(text) => unescape(text),
            Node::Placeholder(_) | Node::Element(_) => "\n".to_string(),
        })
        .collect();
    let is_indented = |line: &str| line.starts_with("  ") || line.starts_with('\t');
    is_plain && text.lines().any(|line| is_indented(line) && !line.trim().is_empty())
}

/// Whether an element is a line with nothing on it, as mail programs write
/// one between paragraphs: `<div><br></div>`, `<p>&nbsp;</p>`.
fn is_empty_line(element: &Element) -> bool {
    /// Whether nodes show nothing, and whether they hold a break or a space.
    fn is_blank(nodes: &[Node]) -> (bool, bool) {
        nodes.iter().fold((true, false), |(blank, has_line), node| {
            let (is_blank, is_line) = match node {
                Node::Text(text) => (unescape(text).trim().is_empty(), text.contains("&nbsp;")),
                Node::Placeholder(_) => (false, false),
                Node::Element(element) if element.name == "br" => (true, true),
                Node::Element(element) if matches!(element.name.as_str(), "div" | "span" | "font" | "b" | "o:p") => {
                    is_blank(&element.children)
                }
                Node::Element(_) => (false, false),
            };
            (blank && is_blank, has_line || is_line)
        })
    }
    matches!(element.name.as_str(), "div" | "p") && is_blank(&element.children) == (true, true)
}

/// The level of a folded quote; `None` for any other element.
fn quote_level(element: &Element) -> Option<usize> {
    (element.name == "details").then(|| element.attribute(LEVEL)?.parse().ok()).flatten()
}

/// The children of a folded quote without the button that opens it and the
/// rule some mail programs draw above the quote.
fn quoted_nodes(quote: &Element) -> Vec<Node> {
    let is_frame = |node: &&Node| match node {
        Node::Text(text) => text.trim().is_empty(),
        Node::Placeholder(_) => false,
        Node::Element(element) => matches!(element.name.as_str(), "summary" | "hr"),
    };
    quote.children.iter().skip_while(is_frame).cloned().collect()
}

/// Whether a body has a quote that is not folded: the sender answers between
/// the quoted lines, so the last quote, which nothing follows, stays too. A
/// `<blockquote>` without the marks of a quote only indents text.
fn has_open_quote(nodes: &[Node]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) | Node::Placeholder(_) => false,
        Node::Element(element) if quote_level(element).is_some() => false,
        Node::Element(element) => {
            let is_quote = element.name == "blockquote"
                && (element.attribute("type") == Some("cite")
                    || element.attribute("class").is_some_and(|classes| classes.contains("gmail_quote")));
            (is_quote && !Lines::of(&element.children).done().is_empty()) || has_open_quote(&element.children)
        }
    })
}

/// Leaves out the quotes the conversation has and makes the others quotes.
///
/// Inputs: the nodes, whether the outermost quotes stay in any case, and what
/// the other messages say. Returns the nodes without folded quotes.
fn settled(nodes: &[Node], keeps: bool, others: &[&OwnText]) -> Vec<Node> {
    let mut out = Vec::with_capacity(nodes.len());
    for node in nodes {
        let Node::Element(element) = node else {
            out.push(node.clone());
            continue;
        };
        let Some(level) = quote_level(element) else {
            let children = settled(&element.children, keeps, others);
            out.push(Node::Element(Element { children, ..element.clone() }));
            continue;
        };
        let inside = quoted_nodes(element);
        let text = Lines::of(&inside);
        let pictures = text.pictures;
        let lines = text.done();
        let is_known = if lines.is_empty() { pictures == 0 } else { is_in_conversation(&lines, pictures, others) };
        if level != FORWARD_LEVEL && !keeps && is_known {
            deeper_quotes(&inside, others, &mut out);
            continue;
        }
        let children = settled(&inside, false, others);
        // A mail program that marks the quote itself needs no second mark.
        let name = if is_marked(&inside) { "section" } else { "blockquote" };
        out.push(Node::Element(Element { name: name.to_string(), attributes: Vec::new(), children }));
    }
    out
}

/// Adds the quotes inside a left-out one that stay themselves.
fn deeper_quotes(nodes: &[Node], others: &[&OwnText], out: &mut Vec<Node>) {
    for node in nodes {
        if let Node::Element(element) = node {
            if quote_level(element).is_some() {
                out.extend(settled(std::slice::from_ref(node), false, others));
            } else {
                deeper_quotes(&element.children, others, out);
            }
        }
    }
}

/// Whether everything in a quote but the line that introduces it stands in a
/// `<blockquote>`.
fn is_marked(nodes: &[Node]) -> bool {
    let mut outside = Lines { skips_marked: true, ..Lines::default() };
    outside.read(nodes);
    let has_marked = outside.has_marked;
    let lines = outside.done();
    has_marked && introduction(&lines.iter().collect::<Vec<_>>()) == lines.len()
}

/// Stands before and after struck text when quotes are compared: text struck
/// out in a quote is not what the other message says.
const STRUCK_SIGN: &str = " \u{1f6ab} ";

/// Whether the address of a link has to be compared: it goes to the web, to
/// mail or to a phone, and its text does not show where.
fn address_counts(link: &Element, href: &str) -> bool {
    let lower = href.trim_start().to_ascii_lowercase();
    let goes_out = ["http://", "https://", "mailto:", "tel:"].iter().any(|scheme| lower.starts_with(scheme));
    goes_out && !shows_address(&Lines::of(&link.children).done().concat(), href)
}

/// Collects the lines of text in nodes, without folded quotes. The address of
/// a link follows its text where [`address_counts`].
#[derive(Debug, Default)]
struct Lines {
    /// The lines so far; the last one may go on.
    lines: Vec<String>,
    /// Whether text in a `<blockquote>` is passed over.
    skips_marked: bool,
    /// Whether text was passed over.
    has_marked: bool,
    /// How many pictures there are.
    pictures: usize,
}

impl Lines {
    /// The lines of nodes.
    fn of(nodes: &[Node]) -> Lines {
        let mut lines = Lines::default();
        lines.read(nodes);
        lines
    }

    /// Reads nodes in document order. A forward is part of the mail; any
    /// other folded quote is not.
    fn read(&mut self, nodes: &[Node]) {
        for node in nodes {
            match node {
                Node::Text(text) => self.add(&unescape(text)),
                Node::Placeholder(_) => {}
                Node::Element(element) if quote_level(element).is_some_and(|level| level != FORWARD_LEVEL) => {
                    self.lines.push(String::new());
                }
                Node::Element(element) if self.skips_marked && element.name == "blockquote" => {
                    self.has_marked = true;
                    self.lines.push(String::new());
                }
                Node::Element(element) => {
                    self.pictures += usize::from(element.name == "img");
                    let name = element.name.as_str();
                    let breaks = LINE_ELEMENTS.contains(&name) || matches!(name, "br" | "hr" | "td" | "th" | "details");
                    if breaks {
                        self.lines.push(String::new());
                    }
                    let is_struck = matches!(name, "s" | "strike" | "del")
                        || element.attribute("class").is_some_and(|c| c.split_whitespace().any(|c| c == STRUCK_CLASS));
                    if is_struck {
                        self.add(STRUCK_SIGN);
                    }
                    self.read(&element.children);
                    if is_struck {
                        self.add(STRUCK_SIGN);
                    }
                    if let Some(address) = element.attribute("href").filter(|href| address_counts(element, href)) {
                        self.add(&format!(" {address} "));
                    }
                    if breaks {
                        self.lines.push(String::new());
                    }
                }
            }
        }
    }

    /// Adds text to the line being read.
    fn add(&mut self, text: &str) {
        match self.lines.last_mut() {
            Some(line) => line.push_str(text),
            None => self.lines.push(text.to_string()),
        }
    }

    /// The lines that are not blank.
    fn done(self) -> Vec<String> {
        self.lines.into_iter().filter(|line| !line.trim().is_empty()).collect()
    }
}

/// The lines of a part of a plain-text mail for comparing. A `>` in front of
/// a number, taken for a quote mark, may be a sign of the number instead.
///
/// Inputs: the lines, and how deep the part around them is, if there is one.
/// Returns the texts and how deep the part is itself.
fn compared_texts(lines: &[QuotedLine], around: Option<usize>) -> (Vec<String>, usize) {
    let shown: Vec<&QuotedLine> = lines.iter().filter(|line| !line.text.trim().is_empty()).collect();
    let before = introduction(&shown.iter().map(|line| &line.text).collect::<Vec<_>>());
    let depth = shown[before..].iter().map(|line| line.depth).min().unwrap_or(0);
    // Without a line that says who wrote it, a deeper part may be no quote.
    let base = around.filter(|_| before == 0).map_or(depth, |around| around.min(depth));
    let is_signed = |line: &QuotedLine| line.depth > base && line.text.starts_with(|c: char| c.is_ascii_digit());
    let text = |line: &QuotedLine| if is_signed(line) { format!(">{}", line.text) } else { line.text.clone() };
    (lines.iter().map(text).collect(), depth)
}

/// Leaves out the quotes of a plain-text mail that the conversation has.
///
/// Inputs: the parts of the mail and what the other messages say. Returns
/// the lines that stay, with the quote depth they have then.
fn settled_lines(parts: &[PlainPart], others: &[&OwnText]) -> Vec<QuotedLine> {
    let mut out: Vec<QuotedLine> = Vec::new();
    let mut outer_depth = 0;
    let mut keeps = false;
    let mut around = None;
    for (index, part) in parts.iter().enumerate() {
        if index == 0 {
            keeps = part.lines.iter().any(|line| line.depth > 0 && !line.text.trim().is_empty());
            out.extend(part.lines.iter().cloned());
            continue;
        }
        let (texts, depth) = compared_texts(&part.lines, around);
        around = Some(depth);
        let stays = part.is_forward || (keeps && index == 1);
        if !stays && is_in_conversation(&texts, 0, others) {
            continue;
        }
        let shown: Vec<&QuotedLine> = part.lines.iter().filter(|line| !line.text.trim().is_empty()).collect();
        let base = shown.first().map_or(0, |line| line.depth);
        // Lines that say who wrote it stand before the marks of the quote they introduce.
        let before = introduction(&shown.iter().map(|line| &line.text).collect::<Vec<_>>());
        let is_marked = shown.len() > before && shown[before..].iter().all(|line| line.depth > base);
        let marks = usize::from(!is_marked);
        out.push(QuotedLine { depth: outer_depth, text: String::new() });
        out.extend(part.lines.iter().map(|line| QuotedLine {
            depth: outer_depth + marks + line.depth.saturating_sub(base),
            text: line.text.clone(),
        }));
        outer_depth += 1;
    }
    out
}

/// Markdown that stays apart from a list right above it.
///
/// Input: the Markdown. A list at its start would go on with the items above,
/// so its bullets are `*`. Returns the Markdown.
fn apart_from_list(markdown: &str) -> String {
    let mut is_first_list = true;
    let lines = markdown.lines().map(|line| {
        is_first_list &= line.is_empty() || line.starts_with("- ") || line.starts_with(' ');
        match line.strip_prefix("- ").filter(|_| is_first_list) {
            Some(item) => format!("* {item}"),
            None => line.to_string(),
        }
    });
    lines.collect::<Vec<_>>().join("\n")
}
