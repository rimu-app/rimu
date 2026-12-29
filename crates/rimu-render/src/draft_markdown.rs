//! HTML of a draft written in another mail client as Markdown to edit here.
//!
//! [`html_to_markdown`] keeps what Markdown can say: paragraphs and lines,
//! bold, italic, struck and code text, links, headings, lists, quotes,
//! tables, preformatted text and images. Colours, fonts and sizes are lost.
//!
//! * The HTML goes through an allow-list of its own first, and what is left
//!   is read with [`crate::simplify::parse`].
//! * Text is collected as [`Piece`]s that each know their [`Style`]; the
//!   marks (`**`, `[…](…)`) are written line by line where the style
//!   changes, so markup that is badly nested in the HTML stays valid.
//! * No word may change: every paragraph is read back as Markdown. When it
//!   does not say what the HTML said, it is written again with every special
//!   character escaped, and then without emphasis.
//!
//! [`crate::copied_markdown`] writes received mail with the same [`Reader`];
//! [`CopyRules`] says what is different there.

use std::collections::{HashMap, HashSet};

use ammonia::Builder;
use pulldown_cmark::{Event, Parser, Tag, TagEnd};

use crate::header_markdown::{is_simple_address, one_line};
use crate::images::file_name_in;
use crate::links::{clean_link, clean_links_in};
use crate::markdown::{destination_is_safe, options, MAX_IMAGE_WIDTH};
use crate::pasted::{grid_of, is_data_table, pipe_table, CELL_BREAK};
use crate::simplify::{parse, Element, Node, BOLD_CLASS};
use crate::url::{cid_for_sending, is_cid_url, is_remote_url};

/// The most characters of an image's name for the clipboard.
const LONGEST_IMAGE_NAME: usize = 120;

/// The most characters of a sign such as an emoji that is sent as a picture.
const LONGEST_SIGN: usize = 8;

/// Elements kept from the HTML. Everything else loses its tags and keeps its
/// text (scripts, styles and titles lose that too).
const KEPT_TAGS: &[&str] = &[
    "a",
    "b",
    "strong",
    "i",
    "em",
    "s",
    "strike",
    "del",
    "code",
    "tt",
    "span",
    "font",
    "img",
    "br",
    "hr",
    "p",
    "div",
    "center",
    "section",
    "article",
    "ul",
    "ol",
    "li",
    "dl",
    "dt",
    "dd",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "blockquote",
    "pre",
    "table",
    "thead",
    "tbody",
    "tfoot",
    "tr",
    "td",
    "th",
    "caption",
];

/// Elements that end the paragraph before them and start a new one after.
const PARAGRAPHS: &[&str] = &["p", "section", "article", "dl", "table", "figure", "details"];

/// Elements whose text is on lines of its own, without a blank line around.
const LINES: &[&str] = &[
    "div",
    "center",
    "li",
    "dt",
    "dd",
    "tr",
    "td",
    "th",
    "caption",
    "thead",
    "tbody",
    "tfoot",
    "address",
    "aside",
    "header",
    "footer",
    "main",
    "nav",
    "hgroup",
    "figcaption",
    "summary",
];

/// The class of an element whose own style makes its text italic; like the
/// next ones it is written by [`crate::copied_markdown`], which has the
/// sender's styles removed before the text is read.
pub(crate) const ITALIC_CLASS: &str = "rimu-copy-i";

/// The class of an element whose own style strikes its text.
pub(crate) const STRUCK_CLASS: &str = "rimu-copy-s";

/// The class of an element whose own style makes its text neither bold nor light.
pub(crate) const PLAIN_CLASS: &str = "rimu-copy-n";

/// The class of an element whose own style keeps its line breaks.
pub(crate) const PRE_CLASS: &str = "rimu-copy-w";

/// The class of an element that is nothing but text with indented lines.
pub(crate) const INDENTED_CLASS: &str = "rimu-copy-p";

/// What is different when received mail is written for the clipboard.
pub(crate) struct CopyRules<'a> {
    /// How many levels the headings go down.
    pub(crate) heading_shift: usize,
    /// The file name of an inline image, by its content id.
    pub(crate) image_name: &'a dyn Fn(&str) -> Option<String>,
}

/// A draft's HTML as Markdown.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DraftMarkdown {
    /// The Markdown, without a line feed at the end.
    pub markdown: String,
    /// The inline images it shows, each once, in order.
    pub images: Vec<DraftImage>,
}

/// An inline image of a draft.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftImage {
    /// The content id the message has the part under.
    pub content_id: String,
    /// The id the Markdown names it by, safe inside `![…](cid:…)`.
    pub written_id: String,
}

/// How a piece of text is written.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct Style {
    /// Where it links to.
    link: Option<String>,
    /// Bold.
    strong: bool,
    /// Italic.
    emphasis: bool,
    /// Struck through.
    strike: bool,
    /// Code.
    code: bool,
}

/// One kind of mark around text, outermost first.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Mark {
    /// A link to an address.
    Link(String),
    /// `**`.
    Strong,
    /// `*`.
    Emphasis,
    /// `~~`.
    Strike,
}

impl Style {
    /// The marks for this style, outermost first.
    ///
    /// Input: whether bold, italic and struck text is marked. Code is not
    /// among them: its text is written by [`code_span`].
    fn marks(&self, emphasised: bool) -> Vec<Mark> {
        let mut marks: Vec<Mark> = self.link.iter().cloned().map(Mark::Link).collect();
        if emphasised {
            marks.extend(self.strong.then_some(Mark::Strong));
            marks.extend(self.emphasis.then_some(Mark::Emphasis));
            marks.extend(self.strike.then_some(Mark::Strike));
        }
        marks
    }

    /// What two styles share, for the space between two pieces of text.
    fn common(&self, other: &Style) -> Style {
        Style {
            link: self.link.clone().filter(|link| other.link.as_ref() == Some(link)),
            strong: self.strong && other.strong,
            emphasis: self.emphasis && other.emphasis,
            strike: self.strike && other.strike,
            code: false,
        }
    }
}

/// A part of a line.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Piece {
    /// Text in one style.
    Text(String, Style),
    /// An image as Markdown, and the style around it.
    Image(String, Style),
}

impl Piece {
    /// The piece's style.
    fn style(&self) -> &Style {
        match self {
            Piece::Text(_, style) | Piece::Image(_, style) => style,
        }
    }
}

/// How much of a paragraph is escaped and marked; each is tried when the one
/// before it does not read back as the same text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Care {
    /// Lines that Markdown would read as anything but text are escaped.
    Usual,
    /// Such lines are escaped with as few marks as they need.
    Light,
    /// As [`Care::Light`], and bold, italic and struck text is not marked.
    LightUnmarked,
    /// Every line is escaped.
    Escaped,
    /// Every line is escaped, and bold, italic and struck text is not marked.
    Unmarked,
}

/// Turn the HTML body of a draft into Markdown.
///
/// Input: the HTML as another mail client wrote it; it is not trusted.
/// Returns the Markdown and the inline images it names. An image that is
/// neither inline, embedded nor on the web is left out.
pub fn html_to_markdown(html: &str) -> DraftMarkdown {
    let clean = sanitizer().clean(html).to_string();
    let (nodes, _) = parse(&clean);
    let mut images = Vec::new();
    let markdown = blocks_of(&nodes, &Style::default(), false, &mut images, Place::default()).join("\n\n");
    DraftMarkdown { markdown, images }
}

/// Received mail as Markdown for the clipboard.
///
/// Inputs: the body, sanitized and without the sender's layout, and the
/// rules. Links lose their tracking parameters, an image is written as its
/// name, and headings go down. Returns the Markdown.
pub(crate) fn nodes_to_markdown(nodes: &[Node], rules: &CopyRules<'_>) -> String {
    let place = Place { copy: Some(rules), ..Place::default() };
    blocks_of(nodes, &Style::default(), false, &mut Vec::new(), place).join("\n\n")
}

/// Where and for what Markdown is written.
#[derive(Clone, Copy, Default)]
struct Place<'a> {
    /// The rules for the clipboard; `None` for a draft.
    copy: Option<&'a CopyRules<'a>>,
    /// Whether it is inside a cell of a table, which holds only lines of text.
    in_cell: bool,
    /// Whether every special character is escaped, since something in one
    /// line would pair up with something in another.
    escapes: bool,
}

/// The allow-list a draft's HTML is read through: [`KEPT_TAGS`] with the
/// attributes that carry links, images, spans and the few styles read here.
fn sanitizer() -> Builder<'static> {
    let mut builder = Builder::default();
    builder.tags(KEPT_TAGS.iter().copied().collect());
    builder.add_clean_content_tags(["title"]);
    builder.generic_attributes(HashSet::from(["style"]));
    let spans: HashSet<&'static str> = HashSet::from(["colspan", "rowspan"]);
    builder.tag_attributes(HashMap::from([
        ("a", HashSet::from(["href"])),
        ("img", HashSet::from(["src", "alt", "width"])),
        ("ol", HashSet::from(["start"])),
        ("td", spans.clone()),
        ("th", spans),
    ]));
    builder.url_schemes(HashSet::from(["http", "https", "mailto", "cid", "data"]));
    builder.link_rel(None);
    builder
}

/// Read nodes into Markdown blocks.
///
/// Inputs: the nodes, the style around them, whether white space in them is
/// kept, the images found so far, which is added to, and the place. Returns
/// the blocks, to be written a blank line apart.
fn blocks_of(
    nodes: &[Node],
    style: &Style,
    keeps_space: bool,
    images: &mut Vec<DraftImage>,
    place: Place<'_>,
) -> Vec<String> {
    let mut reader = Reader { blocks: Vec::new(), lines: vec![Vec::new()], images, place };
    reader.nodes(nodes, style, keeps_space);
    reader.end_paragraph();
    reader.blocks
}

/// Collects Markdown blocks from nodes in document order.
struct Reader<'a> {
    /// The finished blocks.
    blocks: Vec<String>,
    /// The lines of the paragraph being read; never empty.
    lines: Vec<Vec<Piece>>,
    /// The inline images found.
    images: &'a mut Vec<DraftImage>,
    /// Where the blocks go.
    place: Place<'a>,
}

impl Reader<'_> {
    /// Reads nodes; see [`blocks_of`].
    fn nodes(&mut self, nodes: &[Node], style: &Style, keeps_space: bool) {
        for node in nodes {
            match node {
                Node::Text(escaped) => self.text(&unescape(escaped), style, keeps_space),
                // The placeholder of a blocked image: neither use of this has any.
                Node::Placeholder(_) => {}
                Node::Element(element) => self.element(element, style, keeps_space),
            }
        }
    }

    /// Reads one element; see [`blocks_of`].
    fn element(&mut self, element: &Element, around: &Style, keeps_space: bool) {
        let name = element.name.as_str();
        let (style, keeps_space) = styled(element, around, keeps_space, self.place.copy.is_some());
        if let Some(level) = heading_level(name) {
            self.end_paragraph();
            if self.place.copy.is_some() && self.place.in_cell {
                self.nodes(&element.children, &Style { strong: true, ..style }, keeps_space);
                self.end_paragraph();
                return;
            }
            let level = (level + self.place.copy.map_or(0, |rules| rules.heading_shift)).min(6);
            // A heading is one line, and bold without a mark around all of it.
            let plain = Style { strong: false, ..style };
            let text = blocks_of(&element.children, &plain, false, self.images, self.place)
                .join(" ")
                .replace("  \n", " ")
                .replace('\n', " ");
            if !text.is_empty() {
                self.blocks.push(format!("{} {text}", "#".repeat(level)));
            }
            return;
        }
        let is_indented = self.place.copy.is_some() && has_class(element, INDENTED_CLASS);
        match name {
            "br" => self.lines.push(Vec::new()),
            "hr" => {
                self.end_paragraph();
                self.blocks.push("---".to_string());
            }
            "img" => self.image(element, &style),
            // A code block shows neither what is struck out nor a link.
            "pre"
                if self.place.copy.is_some()
                    && (self.place.in_cell
                        || style.strike
                        || style.link.is_some()
                        || has_struck_text(&element.children)) =>
            {
                self.end_paragraph();
                self.nodes(&element.children, &style, true);
                self.end_paragraph();
            }
            _ if name == "pre" || (is_indented && !self.place.in_cell && style == Style::default()) => {
                self.end_paragraph();
                self.preformatted(element);
            }
            "ul" | "ol" => {
                self.end_paragraph();
                let list = self.list(element, &style, keeps_space);
                self.blocks.extend((!list.is_empty()).then_some(list));
            }
            "blockquote" => {
                self.end_paragraph();
                let quoted = blocks_of(&element.children, &style, keeps_space, self.images, self.place).join("\n\n");
                if !quoted.is_empty() {
                    let lines =
                        quoted.lines().map(|line| if line.is_empty() { ">".into() } else { format!("> {line}") });
                    self.blocks.push(lines.collect::<Vec<String>>().join("\n"));
                }
            }
            "table" if is_data_table(element) => {
                self.end_paragraph();
                let mut found = std::mem::take(self.images);
                let cells = std::cell::RefCell::new(&mut found);
                let place = Place { in_cell: true, ..self.place };
                let cell_lines = |cell: &Element, place: Place<'_>| -> Vec<String> {
                    let blocks = blocks_of(&cell.children, &Style::default(), false, &mut cells.borrow_mut(), place);
                    blocks.iter().flat_map(|block| block.lines()).map(|line| line.trim_end().to_string()).collect()
                };
                let grid = grid_of(element, &|cell| {
                    let mut lines = cell_lines(cell, place);
                    if place.copy.is_some() && !lines_read_apart(&lines) {
                        lines = cell_lines(cell, Place { escapes: true, ..place });
                    }
                    lines.join(CELL_BREAK).replace('|', "\\|")
                });
                *self.images = found;
                if self.place.copy.is_some() {
                    for child in &element.children {
                        if matches!(child, Node::Element(child) if child.name == "caption") {
                            self.nodes(std::slice::from_ref(child), &style, keeps_space);
                            self.end_paragraph();
                        }
                    }
                }
                self.blocks.push(pipe_table(&grid));
            }
            _ if PARAGRAPHS.contains(&name) => {
                self.end_paragraph();
                self.nodes(&element.children, &style, keeps_space);
                self.end_paragraph();
            }
            _ if LINES.contains(&name) => {
                self.end_line();
                self.nodes(&element.children, &style, keeps_space);
                self.end_line();
            }
            // Element names are an open set: anything else is inline.
            _ => self.nodes(&element.children, &style, keeps_space),
        }
    }

    /// Adds text to the line being read.
    ///
    /// Inputs: the text, its style, and whether its line breaks are lines
    /// (else white space only separates words).
    fn text(&mut self, text: &str, style: &Style, keeps_space: bool) {
        for (index, part) in text.split('\n').enumerate() {
            if index > 0 && keeps_space {
                self.lines.push(Vec::new());
            } else if index > 0 {
                self.add(Piece::Text(" ".to_string(), style.clone()));
            }
            let part = if self.place.copy.is_some() { clean_links_in(part) } else { part.to_string() };
            let mut spaced: String = part.chars().map(|c| if c.is_whitespace() { ' ' } else { c }).collect();
            let line = self.lines.last().map_or(&[][..], Vec::as_slice);
            if self.place.copy.is_some() && keeps_space && is_blank(line) {
                let space = || part.chars().take_while(|c| c.is_whitespace());
                let width: usize = space().map(|c| if c == '\t' { 4 } else { 1 }).sum();
                if width > 1 || (width > 0 && !line.is_empty()) {
                    // Only a no-break space is still there when Markdown is
                    // read; a mark next to one is not, so it has no style.
                    self.add(Piece::Text("\u{a0}".repeat(width), Style::default()));
                    spaced = spaced.trim_start().to_string();
                }
            }
            if !spaced.is_empty() {
                self.add(Piece::Text(spaced, style.clone()));
            }
        }
    }

    /// Adds a piece to the line being read.
    fn add(&mut self, piece: Piece) {
        if let Some(line) = self.lines.last_mut() {
            line.push(piece);
        }
    }

    /// Adds an image: inline by its content id, embedded or from the web.
    /// For the clipboard only its name is added.
    fn image(&mut self, element: &Element, style: &Style) {
        if let Some(rules) = self.place.copy {
            self.add(Piece::Text(shown_image(element, rules), style.clone()));
            return;
        }
        let Some(source) = element.attribute("src").map(str::trim).filter(|source| !source.is_empty()) else {
            return;
        };
        let destination = if is_cid_url(source) {
            let (_, content_id) = cid_for_sending(source);
            let written_id: String = content_id
                .chars()
                .map(|c| if c.is_ascii_alphanumeric() || ".-_@+$".contains(c) { c } else { '-' })
                .collect();
            let written = format!("cid:{written_id}");
            if !self.images.iter().any(|image| image.content_id == content_id) {
                self.images.push(DraftImage { content_id, written_id });
            }
            written
        } else if crate::url::scheme_of(source).is_some() && destination_is_safe(source, true) {
            destination(source)
        } else {
            return;
        };
        let alt: String = element
            .attribute("alt")
            .unwrap_or_default()
            .chars()
            .filter(|c| !matches!(c, '[' | ']' | '\\'))
            .map(|c| if c.is_whitespace() { ' ' } else { c })
            .collect();
        let width =
            element.attribute("width").and_then(|width| width.trim().trim_end_matches("px").parse::<u32>().ok());
        let size =
            width.filter(|width| (1..=MAX_IMAGE_WIDTH).contains(width)).map(|width| format!("{{width={width}}}"));
        let markdown = format!("![{}]({destination}){}", alt.trim(), size.unwrap_or_default());
        self.add(Piece::Image(markdown, style.clone()));
    }

    /// Adds a `pre` element as a fenced block, its text as it is.
    fn preformatted(&mut self, element: &Element) {
        let mut text = String::new();
        collect_text(&element.children, &mut text);
        let text = if self.place.copy.is_some() { clean_links_in(&text) } else { text };
        let text = text.trim_matches('\n');
        if text.trim().is_empty() {
            return;
        }
        let mut fence = "```".to_string();
        while text.contains(&fence) {
            fence.push('`');
        }
        self.blocks.push(format!("{fence}\n{text}\n{fence}"));
    }

    /// A list as Markdown, its items one under another.
    ///
    /// Inputs: the `ul` or `ol` element, its style and whether white space is
    /// kept. A list between the items belongs to the item before it.
    fn list(&mut self, list: &Element, style: &Style, keeps_space: bool) -> String {
        let mut number = (list.name == "ol")
            .then(|| list.attribute("start").and_then(|start| start.trim().parse::<u32>().ok()).unwrap_or(1));
        let mut items: Vec<String> = Vec::new();
        for child in &list.children {
            let Node::Element(child) = child else {
                continue;
            };
            let style_inside = styled(child, style, keeps_space, self.place.copy.is_some()).0;
            let blocks = blocks_of(&child.children, &style_inside, keeps_space, self.images, self.place);
            let nested = matches!(child.name.as_str(), "ul" | "ol");
            if nested {
                let inner = self.list(child, style, keeps_space);
                if let Some(last) = items.last_mut() {
                    last.push('\n');
                    last.push_str(&indented(&inner, "   "));
                } else {
                    items.push(inner);
                }
                continue;
            }
            if self.place.copy.is_some() && number.is_none() && blocks.is_empty() {
                // A bullet with nothing after it says nothing, and under a
                // line of text it would make a heading of that line.
                continue;
            }
            let marker = number.map_or("- ".to_string(), |number| format!("{number}. "));
            number = number.map(|number| number.saturating_add(1));
            let mut text = String::new();
            for (index, block) in blocks.iter().enumerate() {
                if index > 0 {
                    // A list right under an item's text needs no blank line.
                    let is_list = block.starts_with("- ") || block.starts_with("1. ");
                    text.push_str(if is_list { "\n" } else { "\n\n" });
                }
                text.push_str(block);
            }
            let indent = " ".repeat(marker.len().max(3));
            items.push(format!("{marker}{}", indented(&text, &indent).trim_start()).trim_end().to_string());
        }
        items.join("\n")
    }

    /// Ends the line being read, unless nothing is on it: spaces before a
    /// block are not part of its first line.
    fn end_line(&mut self) {
        match self.lines.last_mut() {
            Some(line) if is_blank(line) => line.clear(),
            Some(_) | None => self.lines.push(Vec::new()),
        }
    }

    /// Ends the paragraph being read: its lines become blocks, one for each
    /// run of lines without an empty line between them.
    fn end_paragraph(&mut self) {
        let lines = std::mem::replace(&mut self.lines, vec![Vec::new()]);
        for paragraph in lines.split(|line| is_blank(line)).filter(|paragraph| !paragraph.is_empty()) {
            let mut tidy: Vec<Vec<Piece>> = paragraph.iter().map(|line| tidy_line(line)).collect();
            if self.place.copy.is_some() {
                tidy = tidy.iter().map(|line| linked_addresses(line)).collect();
                tidy.iter_mut().for_each(|line| bare_addresses(line));
            }
            self.blocks.push(paragraph_markdown(&tidy, self.place));
        }
    }
}

/// Whether Markdown reads the lines of a cell the same together as one by
/// one: no mark in one line pairs up with one in another.
///
/// Input: the lines as Markdown.
fn lines_read_apart(lines: &[String]) -> bool {
    /// What a line of a paragraph says, with neighbouring texts joined. The
    /// word put in front keeps its start from being read as a block, and is
    /// taken off again.
    fn inline(markdown: &str) -> Vec<Event<'static>> {
        let paragraph = format!("x {markdown}");
        let events = pulldown_cmark::TextMergeStream::new(Parser::new_ext(&paragraph, options()));
        let mut events: Vec<Event<'static>> = events
            .filter(|event| !matches!(event, Event::Start(Tag::Paragraph) | Event::End(TagEnd::Paragraph)))
            .map(Event::into_static)
            .collect();
        if let Some(Event::Text(text)) = events.first_mut() {
            *text = text.strip_prefix("x ").unwrap_or(text).to_string().into();
        }
        events.retain(|event| !matches!(event, Event::Text(text) if text.is_empty()));
        events
    }
    let one_by_one: Vec<Vec<Event<'_>>> = lines.iter().map(|line| inline(line)).collect();
    inline(&lines.join(CELL_BREAK)) == one_by_one.join(&Event::InlineHtml(CELL_BREAK.into()))
}

/// Makes links of the mail addresses that stand in angle brackets, as in
/// `Anna <anna@fair.example>`: Markdown reads them as links anyway.
///
/// Input: a tidy line. Returns it with a piece for each such address.
fn linked_addresses(line: &[Piece]) -> Vec<Piece> {
    let mut out = Vec::with_capacity(line.len());
    for piece in line {
        let Piece::Text(text, style) = piece else {
            out.push(piece.clone());
            continue;
        };
        let mut rest = text.as_str();
        let mut from = 0;
        while let Some(open) =
            rest[from..].find('<').map(|at| from + at).filter(|_| style.link.is_none() && !style.code)
        {
            let address = rest[open + 1..].split('>').next().unwrap_or_default();
            if open + 1 + address.len() == rest.len() || !is_simple_address(address) {
                from = open + 1;
                continue;
            }
            if open > 0 {
                out.push(Piece::Text(rest[..open].to_string(), style.clone()));
            }
            let link = Style { link: Some(format!("mailto:{address}")), ..style.clone() };
            out.push(Piece::Text(address.to_string(), link));
            rest = &rest[open + address.len() + 2..];
            from = 0;
        }
        if !rest.is_empty() {
            out.push(Piece::Text(rest.to_string(), style.clone()));
        }
    }
    out
}

/// Takes the angle brackets off around a link that shows its own address:
/// Markdown writes that link in such brackets anyway.
///
/// Input: a tidy line, changed in place.
fn bare_addresses(line: &mut [Piece]) {
    for index in 1..line.len().saturating_sub(1) {
        let is_address = match &line[index] {
            Piece::Text(text, style) => style.link.as_ref().is_some_and(|link| autolink(text, link).is_some()),
            Piece::Image(..) => false,
        };
        let has_brackets = |before: &Piece, after: &Piece| match (before, after) {
            (Piece::Text(before, _), Piece::Text(after, _)) => before.ends_with('<') && after.starts_with('>'),
            (Piece::Image(..), _) | (_, Piece::Image(..)) => false,
        };
        if !is_address || !has_brackets(&line[index - 1], &line[index + 1]) {
            continue;
        }
        if let Piece::Text(before, _) = &mut line[index - 1] {
            before.pop();
        }
        if let Piece::Text(after, _) = &mut line[index + 1] {
            after.remove(0);
        }
    }
}

/// The style and white space inside an element.
///
/// Inputs: the element, the style around it, whether white space around it
/// is kept, and whether it is written for the clipboard. The element's name
/// and the `style` attribute's weight, slant, strike and `white-space` count,
/// for the clipboard the classes that stand for them; a link only with an
/// address that may be sent.
fn styled(element: &Element, around: &Style, keeps_space: bool, copies: bool) -> (Style, bool) {
    let mut style = around.clone();
    let mut keeps_space = keeps_space;
    match element.name.as_str() {
        "b" | "strong" => style.strong = true,
        "i" | "em" => style.emphasis = true,
        "s" | "strike" | "del" => style.strike = true,
        "code" | "tt" => style.code = true,
        "a" => {
            let href = element.attribute("href").map(str::trim).filter(|href| !href.is_empty());
            style.link = href
                .filter(|href| crate::url::scheme_of(href).is_some() && destination_is_safe(href, false))
                .map(|href| if copies { clean_link(href).url } else { href.to_string() });
            if copies {
                // The address of an inline part means nothing outside the mail.
                style.link = style.link.filter(|href| !is_cid_url(href));
            }
        }
        // Other elements have no style of their own.
        _ => {}
    }
    if copies {
        for class in element.attribute("class").unwrap_or_default().split_ascii_whitespace() {
            match class {
                BOLD_CLASS => style.strong = true,
                PLAIN_CLASS => style.strong = false,
                ITALIC_CLASS => style.emphasis = true,
                STRUCK_CLASS => style.strike = true,
                PRE_CLASS => keeps_space = true,
                // Any other class is the sender's.
                _ => {}
            }
        }
        return (style, keeps_space);
    }
    for declaration in element.attribute("style").unwrap_or_default().split(';') {
        let Some((property, value)) = declaration.split_once(':') else {
            continue;
        };
        let value = value.trim().to_ascii_lowercase();
        match property.trim().to_ascii_lowercase().as_str() {
            "font-weight" => {
                style.strong = value.starts_with("bold") || value.parse::<u32>().is_ok_and(|weight| weight >= 600);
            }
            "font-style" => style.emphasis = value.starts_with("italic") || value.starts_with("oblique"),
            "text-decoration" | "text-decoration-line" if value.contains("line-through") => style.strike = true,
            "white-space" => keeps_space = value.starts_with("pre") || value.starts_with("break-spaces"),
            // Other properties have no place in Markdown.
            _ => {}
        }
    }
    (style, keeps_space)
}

/// Whether an element has a class.
fn has_class(element: &Element, class: &str) -> bool {
    element.attribute("class").is_some_and(|classes| classes.split_ascii_whitespace().any(|own| own == class))
}

/// Whether some of the text in nodes is struck out.
fn has_struck_text(nodes: &[Node]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) | Node::Placeholder(_) => false,
        Node::Element(element) => {
            matches!(element.name.as_str(), "s" | "strike" | "del")
                || has_class(element, STRUCK_CLASS)
                || has_struck_text(&element.children)
        }
    })
}

/// The level of a heading element, `None` for any other.
fn heading_level(name: &str) -> Option<usize> {
    ["h1", "h2", "h3", "h4", "h5", "h6"].iter().position(|heading| *heading == name).map(|index| index + 1)
}

/// The serializer's escaped text with its character references read.
pub(crate) fn unescape(escaped: &str) -> String {
    escaped
        .replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&amp;", "&")
}

/// Adds the text under nodes as it is, a break as a line feed.
fn collect_text(nodes: &[Node], text: &mut String) {
    for node in nodes {
        match node {
            Node::Text(escaped) => text.push_str(&unescape(escaped).replace('\u{a0}', " ")),
            Node::Placeholder(_) => {}
            Node::Element(element) if element.name == "br" => text.push('\n'),
            Node::Element(element) => collect_text(&element.children, text),
        }
    }
}

/// Every line of a text after an indent; empty lines stay empty.
fn indented(text: &str, indent: &str) -> String {
    let lines = text.lines().map(|line| if line.is_empty() { String::new() } else { format!("{indent}{line}") });
    lines.collect::<Vec<_>>().join("\n")
}

/// A URL as the destination of a link or an image, in `<…>` when it holds a
/// character that would end it.
fn destination(url: &str) -> String {
    let encoded = url.replace(' ', "%20").replace('<', "%3C").replace('>', "%3E").replace(['\n', '\r', '\t'], "");
    if encoded.contains(['(', ')', '\\']) {
        format!("<{encoded}>")
    } else {
        encoded
    }
}

/// Whether a line shows nothing.
fn is_blank(line: &[Piece]) -> bool {
    line.iter().all(|piece| match piece {
        Piece::Text(text, _) => text.chars().all(|c| matches!(c, ' ' | '\u{a0}' | '\u{200b}' | '\u{feff}')),
        Piece::Image(..) => false,
    })
}

/// A line with single spaces, none at its ends, and neighbours of one style
/// joined. The space between two styles has what both share, since a mark
/// next to a space is not read as one.
fn tidy_line(line: &[Piece]) -> Vec<Piece> {
    // Words, spaces and images in turn; `None` is a space.
    let mut parts: Vec<Option<Piece>> = Vec::new();
    for piece in line {
        match piece {
            Piece::Image(..) => parts.push(Some(piece.clone())),
            Piece::Text(text, style) => {
                for (index, word) in text.split(' ').enumerate() {
                    if index > 0 && parts.last().is_some_and(Option::is_some) {
                        parts.push(None);
                    }
                    if !word.is_empty() {
                        parts.push(Some(Piece::Text(word.to_string(), style.clone())));
                    }
                }
            }
        }
    }
    if parts.last().is_some_and(Option::is_none) {
        parts.pop();
    }
    let mut tidy: Vec<Piece> = Vec::new();
    for (index, part) in parts.iter().enumerate() {
        let next = match part {
            Some(piece) => piece.clone(),
            None => {
                let before = index.checked_sub(1).and_then(|at| parts[at].as_ref()).map(Piece::style);
                let after = parts.get(index + 1).and_then(Option::as_ref).map(Piece::style);
                let style = before.zip(after).map(|(before, after)| {
                    // A space between two words of code belongs to it.
                    if before == after {
                        before.clone()
                    } else {
                        before.common(after)
                    }
                });
                Piece::Text(" ".to_string(), style.unwrap_or_default())
            }
        };
        match (tidy.last_mut(), next) {
            (Some(Piece::Text(text, style)), Piece::Text(more, same)) if *style == same => text.push_str(&more),
            (_, next) => tidy.push(next),
        }
    }
    tidy
}

/// The words that stand for an image: a picture used as a sign is that sign,
/// any other its name (see [`image_name`]) in `[Image: …]`.
fn shown_image(image: &Element, rules: &CopyRules<'_>) -> String {
    let source = image.attribute("src").map(str::trim).unwrap_or_default();
    let alt = one_line(image.attribute("alt").unwrap_or_default());
    if !alt.is_empty()
        && alt.chars().count() <= LONGEST_SIGN
        && alt.chars().all(|c| !c.is_ascii() && !c.is_alphabetic())
    {
        return alt;
    }
    let named = if is_cid_url(source) {
        (rules.image_name)(&cid_for_sending(source).1)
    } else if is_remote_url(source) {
        file_name_in(source)
    } else {
        None
    };
    let name = named.map(|name| one_line(&name)).filter(|name| !name.is_empty()).unwrap_or(alt);
    if name.is_empty() {
        "[Image]".to_string()
    } else {
        format!("[Image: {}]", shortened(&name, LONGEST_IMAGE_NAME))
    }
}

/// The start of a text, with "…" where it is cut to at most `most` characters.
fn shortened(text: &str, most: usize) -> String {
    if text.chars().count() <= most {
        return text.to_string();
    }
    text.chars().take(most - 1).collect::<String>().trim_end().to_string() + "…"
}

/// A paragraph's lines as Markdown that reads back as the same text.
///
/// Inputs: the lines and the place. For the clipboard a line break is one for
/// every Markdown reader (two spaces at the end), and what has to be escaped
/// is escaped lightly first.
fn paragraph_markdown(lines: &[Vec<Piece>], place: Place<'_>) -> String {
    let copies = place.copy.is_some();
    let wanted: String = lines
        .iter()
        .flatten()
        .map(|piece| match piece {
            Piece::Text(text, _) => text.as_str(),
            Piece::Image(..) => "",
        })
        .collect();
    let line_break = if copies { "  \n" } else { "\n" };
    let written = |care: Care| lines.iter().map(|line| line_markdown(line, care)).collect::<Vec<_>>().join(line_break);
    let cares: &[Care] = if place.escapes {
        &[Care::Escaped]
    } else if copies {
        &[Care::Light, Care::LightUnmarked, Care::Escaped]
    } else {
        &[Care::Usual, Care::Escaped]
    };
    for &care in cares {
        let markdown = written(care);
        if text_of_paragraph(&markdown).is_some_and(|text| same_text(&text, &wanted)) {
            return markdown;
        }
    }
    written(Care::Unmarked)
}

/// Whether two texts are the same but for white space.
fn same_text(one: &str, other: &str) -> bool {
    one.chars().filter(|c| !c.is_whitespace()).eq(other.chars().filter(|c| !c.is_whitespace()))
}

/// The text Markdown shows, images aside, when it is one paragraph of text,
/// emphasis, code, links and images; `None` when it is anything else.
fn text_of_paragraph(markdown: &str) -> Option<String> {
    let mut text = String::new();
    let mut in_image = 0usize;
    let mut paragraphs = 0;
    for event in Parser::new_ext(markdown, options()) {
        match event {
            Event::Start(Tag::Paragraph) => paragraphs += 1,
            Event::Start(Tag::Image { .. }) => in_image += 1,
            Event::End(TagEnd::Image) => in_image = in_image.saturating_sub(1),
            Event::Start(Tag::Emphasis | Tag::Strong | Tag::Strikethrough | Tag::Link { .. }) => {}
            Event::Start(_) => return None,
            Event::Text(part) | Event::Code(part) if in_image == 0 => text.push_str(&part),
            Event::Text(_) | Event::Code(_) => {}
            Event::SoftBreak | Event::HardBreak => text.push('\n'),
            Event::End(_) => {}
            // Raw HTML, rules, footnotes, task marks and what a later
            // version of the parser adds are none of a paragraph's parts.
            _ => return None,
        }
    }
    (paragraphs == 1).then_some(widthless(&text))
}

/// A text without the `{width=N}` that sizes an image.
fn widthless(text: &str) -> String {
    let mut rest = text;
    let mut kept = String::with_capacity(text.len());
    while let Some(start) = rest.find("{width=") {
        let Some(end) = rest[start..].find('}') else {
            break;
        };
        kept.push_str(&rest[..start]);
        rest = &rest[start + end + 1..];
    }
    kept + rest
}

/// Whether Markdown reads a line as nothing but its text, first in a
/// paragraph and further on.
fn reads_as_text(line: &str) -> bool {
    let is_plain = |markdown: &str, wanted: &str| {
        let events: Vec<Event<'_>> = Parser::new_ext(markdown, options()).collect();
        let mut text = String::new();
        for event in &events {
            match event {
                Event::Start(Tag::Paragraph) | Event::End(TagEnd::Paragraph) => {}
                Event::Text(part) => text.push_str(part),
                Event::SoftBreak => text.push('\n'),
                // Any other event means the line is more than text.
                _ => return false,
            }
        }
        text == wanted
    };
    let line = line.trim();
    let after = format!("x\n{line}");
    line.is_empty() || (is_plain(line, line) && is_plain(&after, &after))
}

/// One tidy line as Markdown.
///
/// Inputs: the line and how carefully it is written. Marks open and close
/// where the style changes; a link whose text is its address is `<address>`.
fn line_markdown(line: &[Piece], care: Care) -> String {
    let plain: String = line
        .iter()
        .map(|piece| match piece {
            Piece::Text(text, _) => text.as_str(),
            Piece::Image(..) => "",
        })
        .collect();
    let escapes = match care {
        Care::Usual | Care::Light | Care::LightUnmarked => !reads_as_text(&plain),
        Care::Escaped | Care::Unmarked => true,
    };
    let emphasised = match care {
        Care::Usual | Care::Light | Care::Escaped => true,
        Care::LightUnmarked | Care::Unmarked => false,
    };
    let escape = match care {
        Care::Light | Care::LightUnmarked => lightly_escaped,
        Care::Usual | Care::Escaped | Care::Unmarked => escaped,
    };
    let mut out = String::new();
    let mut open: Vec<Mark> = Vec::new();
    for (index, piece) in line.iter().enumerate() {
        let alone = |link: &String| {
            let same = |at: Option<usize>| {
                at.and_then(|at| line.get(at)).is_some_and(|other| other.style().link.as_ref() == Some(link))
            };
            !same(index.checked_sub(1)) && !same(Some(index + 1))
        };
        if let Piece::Text(text, style) = piece {
            if let Some(address) = style.link.as_ref().filter(|link| alone(link)).and_then(|link| autolink(text, link))
            {
                let marks = Style { link: None, ..style.clone() }.marks(emphasised);
                switch(&mut out, &mut open, marks);
                out.push_str(&address);
                continue;
            }
        }
        switch(&mut out, &mut open, piece.style().marks(emphasised));
        match piece {
            Piece::Image(markdown, _) => out.push_str(markdown),
            Piece::Text(text, style) if style.code => out.push_str(&code_span(text)),
            Piece::Text(text, _) if escapes => out.push_str(&escape(text)),
            Piece::Text(text, _) => out.push_str(text),
        }
    }
    switch(&mut out, &mut open, Vec::new());
    out
}

/// Closes the marks that end and opens those that start.
///
/// Inputs: the Markdown so far, the open marks, outermost first, and the
/// marks wanted next.
fn switch(out: &mut String, open: &mut Vec<Mark>, wanted: Vec<Mark>) {
    let kept = open.iter().zip(&wanted).take_while(|(one, other)| one == other).count();
    for mark in open.drain(kept..).rev() {
        match mark {
            Mark::Link(url) => out.push_str(&format!("]({})", destination(&url))),
            Mark::Strong => out.push_str("**"),
            Mark::Emphasis => out.push('*'),
            Mark::Strike => out.push_str("~~"),
        }
    }
    for mark in &wanted[kept..] {
        out.push_str(match mark {
            Mark::Link(_) => "[",
            Mark::Strong => "**",
            Mark::Emphasis => "*",
            Mark::Strike => "~~",
        });
    }
    *open = wanted;
}

/// A link that shows its own address, as `<address>`.
///
/// Inputs: the link's text and its URL. Returns `None` when the text says
/// something else, or holds a character that ends such a link.
fn autolink(text: &str, url: &str) -> Option<String> {
    let shown = url.strip_prefix("mailto:").unwrap_or(url);
    (text == shown && !text.contains([' ', '<', '>', '\\'])).then(|| format!("<{text}>"))
}

/// Text as code, between more backquotes than it holds in a row.
fn code_span(text: &str) -> String {
    let mut fence = "`".to_string();
    while text.contains(&fence) {
        fence.push('`');
    }
    let pad = if text.starts_with('`') || text.ends_with('`') { " " } else { "" };
    format!("{fence}{pad}{text}{pad}{fence}")
}

/// Text with the characters escaped that Markdown gives a meaning anywhere,
/// and those it gives one at the start of a line there.
///
/// Input: the text, which may be the start of a line. Whoever uses it checks
/// that the result reads as the text.
pub(crate) fn lightly_escaped(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    let digits = text.chars().take_while(char::is_ascii_digit).count();
    for (index, c) in text.char_indices() {
        let starts = index == 0 && "#>+-=:".contains(c);
        let numbers = index == digits && digits > 0 && matches!(c, '.' | ')');
        let refers = c == '&' && text[index + 1..].starts_with(|c: char| c.is_ascii_alphanumeric() || c == '#');
        if starts || numbers || refers || "\\`*_[]<~|".contains(c) {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// Text with every character Markdown gives a meaning escaped.
pub(crate) fn escaped(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    for c in text.chars() {
        if "\\`*_[]<>#+-.!|~&=(){}:".contains(c) {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::markdown_to_email;

    /// The Markdown of a draft's HTML.
    fn markdown(html: &str) -> String {
        html_to_markdown(html).markdown
    }

    #[test]
    fn a_draft_as_mail_programs_write_it_keeps_its_formatting() {
        // Gmail, Apple Mail and Outlook in turn.
        assert_eq!(
            markdown(
                "<div dir=\"ltr\">Hi <b>Anna</b>,<div><br></div><div>see <a href=\"https://x.io/a?b=1&amp;c=2\">the \
                 <i>plan</i></a> and <s>not</s> this.</div><ul><li>one</li><li>two<ul><li>deep</li></ul></li></ul></div>"
            ),
            "Hi **Anna**,\n\nsee [the *plan*](https://x.io/a?b=1&c=2) and ~~not~~ this.\n\n- one\n- two\n   - deep"
        );
        assert_eq!(
            markdown(
                "<html><head><style>p{color:red}</style><title>t</title></head><body>One<div>Two&nbsp; words</div>\
                 <div><br></div><blockquote type=\"cite\"><div>Old</div><p>older</p></blockquote></body></html>"
            ),
            "One\nTwo words\n\n> Old\n>\n> older"
        );
        assert_eq!(
            markdown(
                "<p class=\"MsoNormal\"><span style=\"font-weight:bold;color:red\">Total: </span>\n5</p>\
                 <h2>Next <b>steps</b></h2><ol start=\"3\"><li><p>three</p></li><li>four</li></ol><hr>\
                 <pre>a  b\n  c</pre>"
            ),
            "**Total:** 5\n\n## Next **steps**\n\n3. three\n4. four\n\n---\n\n```\na  b\n  c\n```"
        );
    }

    #[test]
    fn pictures_stay_where_they_were() {
        let draft = html_to_markdown(
            "<p>See <img src=\"cid:a%20(1)@x\" alt=\"the [map]\" width=\"320\"> and \
             <a href=\"https://x.io\"><img src=\"https://x.io/a(1).png\"></a><img src=\"file:///etc/x\"></p>",
        );
        assert_eq!(
            draft.markdown,
            "See ![the map](cid:a--1-@x){width=320} and [![](<https://x.io/a(1).png>)](https://x.io)"
        );
        let image = DraftImage { content_id: "a (1)@x".to_string(), written_id: "a--1-@x".to_string() };
        assert_eq!(draft.images, [image]);
        assert!(markdown_to_email(&draft.markdown).html.contains("src=\"cid:a--1-@x\" alt=\"the map\" width=\"320\""));
    }

    #[test]
    fn a_table_keeps_the_links_in_its_cells() {
        assert_eq!(
            markdown(
                "<table><tr><td>Name</td><td>Site</td></tr><tr><td>A|B</td><td><a href=\"https://x.io\">x</a><br>\
                 <b>new</b></td></tr></table>"
            ),
            "| Name | Site                         |\n| ---- | ---------------------------- |\n\
             | A\\|B | [x](https://x.io)<br>**new** |"
        );
    }

    #[test]
    fn links_only_go_where_mail_may_link() {
        assert_eq!(
            markdown(
                "<a href=\"https://x.io/\">https://x.io/</a> <a href=\"mailto:a@x.io\">a@x.io</a> \
                 <a href=\"javascript:x()\">no</a> <a href=\"https://x.io/a_(b)\">b</a>"
            ),
            "<https://x.io/> <a@x.io> no [b](<https://x.io/a_(b)>)"
        );
    }

    /// What was typed is what is read, whatever characters it has.
    #[test]
    fn no_word_changes_on_the_way() {
        assert_eq!(markdown("<div>snake_case, 5 * 3 and a@x.io [1]</div>"), "snake_case, 5 * 3 and a@x.io [1]");
        for text in [
            "*not bold* and _this_",
            "# no heading",
            "- no list",
            "1. no list",
            "> no quote",
            "    no code",
            "a `tick` and &amp;amp; and &amp;lt;b&amp;gt;",
            "&lt;b&gt;tag&lt;/b&gt;",
            "[x](y) ~~z~~ \\* http://a_b_c",
            "| a | b |",
            "===",
            "---",
        ] {
            for html in
                [format!("<div>{text}</div>"), format!("<div>x</div><div>{text}</div>"), format!("<li>{text}</li>")]
            {
                let written = markdown(&html);
                let sent = markdown_to_email(&written).html;
                let shown = markdown(&sent);
                assert_eq!(shown, written, "{html}");
                assert!(!sent.contains("<strong>") && !sent.contains("<h1>") && !sent.contains("<ul>"), "{sent}");
                let wanted = unescape(text).split_whitespace().collect::<String>();
                let bare: String = parse(&sent).0.iter().map(|node| bare_text(std::slice::from_ref(node))).collect();
                assert!(bare.split_whitespace().collect::<String>().ends_with(&wanted), "{bare} for {text}");
            }
        }
    }

    /// The text under nodes.
    fn bare_text(nodes: &[Node]) -> String {
        let mut text = String::new();
        collect_text(nodes, &mut text);
        text
    }

    /// Marks that Markdown would not read as marks are given up, not shown.
    #[test]
    fn emphasis_that_cannot_be_written_is_dropped() {
        assert_eq!(
            markdown("<b>Hel</b>lo <b> spaced </b>out <b>a</b><b><i>b</i></b>"),
            "**Hel**lo **spaced** out **a*b***"
        );
        assert_eq!(markdown("<p><b>Note:</b>text</p>"), "Note\\:text");
        assert_eq!(markdown("<b><div>one</div><div>two</div></b>"), "**one**\n**two**");
    }
}
