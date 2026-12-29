//! Received mail as Markdown for the clipboard, as the reading view shows it.
//!
//! [`CopiedText`] reads a mail once; [`CopiedText::to_markdown`] writes it:
//!
//! * The body goes through the steps of [`crate::sanitize`]'s rendering:
//!   sanitized, laid out, translated, matches marked, quotes folded. What the
//!   reading view folds is therefore what is folded here ([`crate::quotes`]).
//! * A folded quote is left out, one that is open on screen stays, as a
//!   quote. What is not folded stays: answers between quoted lines, and a
//!   forwarded message, which is written as a quote.
//! * In a conversation, [`missing_quotes`] finds the folded messages that are
//!   nowhere in it, which stay too.
//! * The rest is simplified ([`crate::simplify`]), which drops what the
//!   sender hid and tables that only lay the mail out. What the sender's
//!   styles say about the text itself is kept as classes first.
//! * [`crate::draft_markdown`] and [`crate::plain_markdown`] write it.

use crate::draft_markdown::{
    nodes_to_markdown, unescape, CopyRules, INDENTED_CLASS, ITALIC_CLASS, PLAIN_CLASS, PRE_CLASS, STRUCK_CLASS,
};
use crate::matches::{mark_body, MatchFinder, MARK_CLASS};
use crate::plain_markdown::{plain_to_markdown, QuotedLine};
use crate::quoted_text::{introduction, is_in_conversation, shows_address, OwnText, Picture};
use crate::quotes::{fold_html_with, plain_folding, without_marks, Forwards, FORWARD_LEVEL, LINE_ELEMENTS};
use crate::sanitize::{body_for_copying, Layout, RemoteContent};
use crate::simplify::{declarations, parse, simplify, write_nodes, Element, Node};
use crate::trackers::TrackerList;
use crate::translate::{translate_body, translate_plain_text, FragmentTranslator};
use crate::url::{cid_for_sending, is_cid_url, is_remote_url};

/// The attribute the folding writes a quote's level in.
const LEVEL: &str = "data-rimu-level";

/// The attribute that numbers the folded quotes in document order, from 0.
const NUMBER: &str = "data-rimu-quote";

/// The folded quotes that are open on screen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OpenQuotes {
    /// Those down to a level; 0 for none, 1 for the message being answered.
    Levels(usize),
    /// Those at these places among the folded quotes, in document order from
    /// 0. One inside a closed quote does not show.
    These(Vec<usize>),
}

impl OpenQuotes {
    /// Whether a quote is open.
    ///
    /// Inputs: its place and its level.
    fn has(&self, index: usize, level: usize) -> bool {
        match self {
            OpenQuotes::Levels(levels) => level <= *levels,
            OpenQuotes::These(places) => places.contains(&index),
        }
    }
}

/// How the reading view shows a mail.
pub struct ShownMail<'a> {
    /// Whether the subject says it is a forward.
    pub is_forward: bool,
    /// The layout of an HTML mail.
    pub layout: Layout,
    /// Whether its remote images are loaded.
    pub remote_content: RemoteContent,
    /// Finds the search matches that are marked, if there is a search.
    pub matches: Option<&'a MatchFinder<'a>>,
    /// Translates the text; `None` shows it as it was written.
    pub translate: Option<&'a FragmentTranslator<'a>>,
    /// The quotes that are open.
    pub open: OpenQuotes,
    /// What tells an inline image from others, by its content id: a digest of
    /// its bytes, or `None` when the mail does not hold it. Only a
    /// conversation needs it ([`missing_quotes`]).
    pub image_digest: &'a dyn Fn(&str) -> Option<String>,
}

/// How a mail is written; see [`CopiedText::to_markdown`].
pub struct CopyOptions<'a> {
    /// How many levels the headings in the mail go down, so that they stay
    /// below the heading above it (6 is the lowest).
    pub heading_shift: usize,
    /// The file name of an inline image, by its content id.
    pub image_name: &'a dyn Fn(&str) -> Option<String>,
}

/// A mail read for copying.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedText {
    /// The body as it is shown, with its quotes found.
    body: Body,
    /// What the mail says itself, as it was written.
    own: OwnText,
    /// Its folded quotes, in document order.
    quotes: Vec<Quote>,
}

/// A folded quote.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Quote {
    /// Its lines as they were written, without the quotes inside it.
    lines: Vec<String>,
    /// Its pictures.
    pictures: Vec<Picture>,
    /// Whether it shows: it is open, and so is every quote around it.
    is_open: bool,
}

/// The body of a mail with its quotes found.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Body {
    /// An HTML body: folded quotes are `<details>` elements.
    Html(Vec<Node>),
    /// A plain text: the sender's own part, then the forwarded message and
    /// the quotes, each inside the one before it.
    Plain(Vec<PlainPart>),
}

/// A part of a plain-text mail.
#[derive(Debug, Clone, PartialEq, Eq)]
struct PlainPart {
    /// Its lines, up to the next part.
    lines: Vec<QuotedLine>,
    /// What it is.
    kind: PartKind,
}

/// What a part of a plain-text mail is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PartKind {
    /// The sender's own text.
    Own,
    /// A forwarded message.
    Forward,
    /// The folded quote at this place.
    Quote(usize),
}

impl CopiedText {
    /// Reads an HTML mail.
    ///
    /// Inputs: the body as sent, the known trackers, and how it is shown.
    pub fn from_html(html: &str, trackers: &TrackerList, shown: &ShownMail<'_>) -> CopiedText {
        let clean = body_for_copying(html, shown.remote_content, trackers);
        let original = folded_html(&clean, shown, None);
        let own = Lines::of(&original);
        let pictures = pictures(&own.images, shown);
        let mut quotes = Vec::new();
        collect_quotes(&original, shown, true, &mut quotes);
        let nodes = match shown.translate {
            None => original,
            Some(translate) => {
                let translated = folded_html(&clean, shown, Some(translate));
                let mut found = Vec::new();
                collect_quotes(&translated, shown, true, &mut found);
                // Translated labels can be folded otherwise. A quote is then
                // known by its translation only.
                if found.len() != quotes.len() {
                    quotes = found;
                }
                translated
            }
        };
        CopiedText { own: OwnText::new(&own.done(), pictures), quotes, body: Body::Html(nodes) }
    }

    /// Reads a plain-text mail.
    ///
    /// Inputs: the decoded text, and how it is shown.
    pub fn from_plain_text(text: &str, shown: &ShownMail<'_>) -> CopiedText {
        let original = plain_parts(text, shown.is_forward);
        let own: Vec<String> = original
            .iter()
            .filter(|part| match part.kind {
                PartKind::Own | PartKind::Forward => true,
                PartKind::Quote(_) => false,
            })
            .flat_map(|part| compared_texts(&part.lines, None).0)
            .collect();
        let mut quotes = plain_quotes(&original, &shown.open);
        let parts = match shown.translate {
            None => original,
            Some(translate) => {
                let translated = plain_parts(&translate_plain_text(text, translate), shown.is_forward);
                let found = plain_quotes(&translated, &shown.open);
                if found.len() != quotes.len() {
                    quotes = found;
                }
                translated
            }
        };
        CopiedText { own: OwnText::new(&own, Vec::new()), quotes, body: Body::Plain(parts) }
    }

    /// Writes the mail as Markdown.
    ///
    /// Inputs: the places of the folded quotes that stay although they are
    /// closed (see [`missing_quotes`]), and the options. Returns the text to
    /// stand after a list of header lines, without blank lines around it.
    pub fn to_markdown(&self, kept: &[usize], options: &CopyOptions<'_>) -> String {
        let stays = |index: usize| kept.contains(&index) || self.quotes.get(index).is_some_and(|quote| quote.is_open);
        let markdown = match &self.body {
            Body::Html(nodes) => {
                let rules = CopyRules { heading_shift: options.heading_shift, image_name: options.image_name };
                nodes_to_markdown(&settled(nodes, &stays), &rules)
            }
            Body::Plain(parts) => plain_to_markdown(&settled_lines(parts, &stays)),
        };
        apart_from_list(&markdown)
    }
}

/// The folded quotes to copy with a conversation although they are closed:
/// each message that is quoted in it and nowhere else in the copy.
///
/// Input: the messages, oldest first. A quote is taken for a message of the
/// conversation only when that says all the quote says
/// (`crate::quoted_text`). In doubt it stays, at the first message that
/// has it. Returns the places of the quotes that stay, message by message.
pub fn missing_quotes(messages: &[&CopiedText]) -> Vec<Vec<usize>> {
    let own_text = |quote: &Quote| OwnText::new(&said(quote), quote.pictures.clone());
    // The quotes the copy has already, beginning with those open on screen.
    let mut copied: Vec<OwnText> =
        messages.iter().flat_map(|mail| &mail.quotes).filter(|quote| quote.is_open).map(own_text).collect();
    let mut missing = Vec::with_capacity(messages.len());
    for (index, mail) in messages.iter().enumerate() {
        let mut stay = Vec::new();
        for (place, quote) in mail.quotes.iter().enumerate().filter(|(_, quote)| !quote.is_open) {
            if quote.pictures.is_empty() && said(quote).is_empty() {
                continue;
            }
            let others = messages.iter().enumerate().filter(|(other, _)| *other != index).map(|(_, m)| &m.own);
            let others: Vec<&OwnText> = others.chain(&copied).collect();
            if !is_in_conversation(&quote.lines, &quote.pictures, &others) {
                stay.push(place);
                copied.push(own_text(quote));
            }
        }
        missing.push(stay);
    }
    missing
}

/// The lines of a quote after those that introduce it.
fn said(quote: &Quote) -> Vec<String> {
    let shown: Vec<&String> = quote.lines.iter().filter(|line| !line.trim().is_empty()).collect();
    shown[introduction(&shown)..].iter().map(|line| line.to_string()).collect()
}

/// An HTML body as the reading view folds it, without the sender's layout.
///
/// Inputs: the body from [`body_for_copying`], how it is shown, and the
/// translator, if it is to be translated. Returns the nodes. Each folded
/// quote is a `<details>` with its place in [`NUMBER`].
fn folded_html(clean: &str, shown: &ShownMail<'_>, translate: Option<&FragmentTranslator<'_>>) -> Vec<Node> {
    let folded = |body: String| {
        let body = translate.map_or_else(|| body.clone(), |translate| translate_body(&body, translate));
        let body = shown.matches.map_or_else(|| body.clone(), |find| mark_body(&body, find));
        let (nodes, css) = parse(&fold_html_with(&body, shown.is_forward, Forwards::Mark));
        (numbered(nodes, &mut 0), css)
    };
    match shown.layout {
        Layout::AsSent => {
            let (nodes, css) = folded(clean.to_string());
            parse(&simplified(nodes, &css)).0
        }
        Layout::Simplified => {
            let (nodes, css) = parse(clean);
            folded(simplified(nodes, &css)).0
        }
    }
}

/// Simplifies a body and keeps what its styles say about the text.
///
/// Inputs: its nodes and its style sheets. Returns the HTML.
fn simplified(nodes: Vec<Node>, css: &str) -> String {
    let mut styled = format!("<style>{css}</style>");
    write_nodes(&keep_text_styles(nodes), &mut styled);
    simplify(&styled)
}

/// Numbers the folded quotes, and takes out what the reading view adds to a
/// mail: the marks of search matches and what stands for blocked images.
///
/// Inputs: the nodes and the next number. Returns the nodes.
fn numbered(nodes: Vec<Node>, next: &mut usize) -> Vec<Node> {
    let mut out: Vec<Node> = Vec::with_capacity(nodes.len());
    for node in nodes {
        match node {
            Node::Placeholder(_) => {}
            Node::Text(text) => match out.last_mut() {
                // A match is part of the text around it.
                Some(Node::Text(before)) => before.push_str(&text),
                Some(_) | None => out.push(Node::Text(text)),
            },
            Node::Element(element) if element.name == "mark" && element.attribute("class") == Some(MARK_CLASS) => {
                for child in numbered(element.children, next) {
                    match (out.last_mut(), child) {
                        (Some(Node::Text(before)), Node::Text(text)) => before.push_str(&text),
                        (_, child) => out.push(child),
                    }
                }
            }
            Node::Element(mut element) => {
                if quote_level(&element).is_some_and(|level| level != FORWARD_LEVEL) {
                    element.attributes.push((NUMBER.to_string(), next.to_string()));
                    *next += 1;
                }
                element.children = numbered(element.children, next);
                out.push(Node::Element(element));
            }
        }
    }
    out
}

/// Collects the folded quotes in nodes.
///
/// Inputs: the nodes, how the mail is shown, whether the nodes show, and the
/// list, where each quote goes to its place. A quote that simplifying dropped
/// has nothing to say.
fn collect_quotes(nodes: &[Node], shown: &ShownMail<'_>, is_visible: bool, quotes: &mut Vec<Quote>) {
    for node in nodes {
        let Node::Element(element) = node else {
            continue;
        };
        let Some((level, place)) = quote_level(element).zip(quote_place(element)) else {
            collect_quotes(&element.children, shown, is_visible, quotes);
            continue;
        };
        let inside = quoted_nodes(element);
        let is_open = is_visible && shown.open.has(place, level);
        let text = Lines::of(&inside);
        if quotes.len() <= place {
            quotes.resize(place + 1, Quote::default());
        }
        quotes[place] = Quote { pictures: pictures(&text.images, shown), lines: text.done(), is_open };
        collect_quotes(&inside, shown, is_open, quotes);
    }
}

/// What is known of images.
///
/// Inputs: their sources, and how the mail is shown. An image on the web is
/// known by its address; one that Gmail quotes has it after the `#` of the
/// address Gmail loads it from.
fn pictures(sources: &[String], shown: &ShownMail<'_>) -> Vec<Picture> {
    let known = |source: &String| {
        if is_cid_url(source) {
            let id = cid_for_sending(source).1;
            return (shown.image_digest)(&id).map_or(Picture::Absent(id), Picture::Known);
        }
        let original = source.rsplit_once('#').map(|(_, original)| original).filter(|original| is_remote_url(original));
        Picture::Known(original.unwrap_or(source).to_string())
    };
    sources.iter().map(known).collect()
}

/// Splits a plain-text mail where the reading view folds it.
///
/// Inputs: the text and whether the mail is a forward. Returns its parts.
fn plain_parts(text: &str, is_forward: bool) -> Vec<PlainPart> {
    let folding = plain_folding(text, is_forward);
    let quotes = folding.quotes.iter().enumerate().map(|(place, &start)| (start, PartKind::Quote(place)));
    let starts: Vec<(usize, PartKind)> =
        folding.forward.map(|start| (start, PartKind::Forward)).into_iter().chain(quotes).collect();
    let mut parts = Vec::with_capacity(starts.len() + 1);
    let mut from = (0, PartKind::Own);
    for next in starts.into_iter().chain([(text.len(), PartKind::Own)]) {
        parts.push(PlainPart { lines: text[from.0..next.0].lines().map(quoted_line).collect(), kind: from.1 });
        from = next;
    }
    parts
}

/// The folded quotes of a plain-text mail.
///
/// Inputs: its parts and the quotes that are open. Returns the quotes.
fn plain_quotes(parts: &[PlainPart], open: &OpenQuotes) -> Vec<Quote> {
    let mut quotes = Vec::new();
    let mut around = None;
    let mut is_visible = true;
    for part in parts {
        let (lines, depth) = compared_texts(&part.lines, around);
        match part.kind {
            PartKind::Own => {}
            PartKind::Forward => around = Some(depth),
            PartKind::Quote(place) => {
                around = Some(depth);
                is_visible &= open.has(place, place + 1);
                quotes.push(Quote { lines, pictures: Vec::new(), is_open: is_visible });
            }
        }
    }
    quotes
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

/// The place of a folded quote among all of them; `None` for any other
/// element.
fn quote_place(element: &Element) -> Option<usize> {
    element.attribute(NUMBER)?.parse().ok()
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

/// Leaves out the folded quotes that do not stay and makes the others, and a
/// forwarded message, quotes.
///
/// Inputs: the nodes, and whether the folded quote at a place stays. Returns
/// the nodes without folded quotes.
fn settled(nodes: &[Node], stays: &dyn Fn(usize) -> bool) -> Vec<Node> {
    let mut out = Vec::with_capacity(nodes.len());
    for node in nodes {
        let Node::Element(element) = node else {
            out.push(node.clone());
            continue;
        };
        if quote_level(element).is_none() {
            let children = settled(&element.children, stays);
            out.push(Node::Element(Element { children, ..element.clone() }));
            continue;
        }
        let inside = quoted_nodes(element);
        if quote_place(element).is_some_and(|place| !stays(place)) {
            deeper_quotes(&inside, stays, &mut out);
            continue;
        }
        let children = settled(&inside, stays);
        // A mail program that marks the quote itself needs no second mark.
        let name = if is_marked(&inside) { "section" } else { "blockquote" };
        out.push(Node::Element(Element { name: name.to_string(), attributes: Vec::new(), children }));
    }
    out
}

/// Adds the quotes inside a left-out one that stay themselves.
fn deeper_quotes(nodes: &[Node], stays: &dyn Fn(usize) -> bool, out: &mut Vec<Node>) {
    for node in nodes {
        if let Node::Element(element) = node {
            if quote_level(element).is_some() {
                out.extend(settled(std::slice::from_ref(node), stays));
            } else {
                deeper_quotes(&element.children, stays, out);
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
    /// The source of each image.
    images: Vec<String>,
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
                    if element.name == "img" {
                        self.images.push(element.attribute("src").unwrap_or_default().trim().to_string());
                    }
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

/// Leaves out the folded quotes of a plain-text mail that do not stay.
///
/// Inputs: the parts of the mail, and whether the quote at a place stays.
/// Returns the lines that are left, with the quote depth they have then.
fn settled_lines(parts: &[PlainPart], stays: &dyn Fn(usize) -> bool) -> Vec<QuotedLine> {
    let mut out: Vec<QuotedLine> = Vec::new();
    let mut outer_depth = 0;
    for part in parts {
        match part.kind {
            PartKind::Own => {
                out.extend(part.lines.iter().cloned());
                continue;
            }
            PartKind::Quote(place) if !stays(place) => continue,
            PartKind::Forward | PartKind::Quote(_) => {}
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
