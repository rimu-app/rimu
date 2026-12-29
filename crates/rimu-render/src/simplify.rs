//! Simplifying a mail: the sender's words, links, lists and pictures
//! without the sender's layout, so the reader's own font and colours apply.
//!
//! [`simplify`] rewrites a sanitized body (after trackers are removed and
//! blocked images replaced, before translation, match marking and quote
//! folding):
//!
//! * What the sender hid is removed first, while the styles that hide it
//!   are still there: `display:none`, `visibility:hidden`, `opacity:0`,
//!   `mso-hide:all`, a zero height or width with `overflow:hidden`, a zero
//!   `font-size`, and elements whose class or id a `<style>` rule hides for
//!   every screen. That is mostly preheader text.
//! * `<style>` elements go, and the attributes `style`, `bgcolor`,
//!   `background`, `align`, `valign`, `width`, `height` (kept on images),
//!   `color`, `face`, `size`, `border`, `cellpadding`, `cellspacing`,
//!   `nowrap`, `hspace` and `vspace`. `class`, `id`, `dir`, `lang`, `type`
//!   and the rest stay; quote folding reads some of them.
//! * `<font>` is unwrapped and `<center>` becomes a plain block.
//! * A layout table becomes plain blocks in reading order, one
//!   `<div class="rimu-cell">` for each cell with something in it. A data
//!   table stays a table: one with header cells, with a border, or with
//!   two or more rows of the same number (two or more) of short cells.
//! * Spacer images (3 px or less in either direction) go; other images keep
//!   their declared size, which the base style caps to the line width.
//! * Text the sender made large or bold keeps that as the classes `rimu-h`
//!   and `rimu-b`, which the base style draws in the reader's font.
//! * Blocks left with nothing to show go, and a run of more than two line
//!   breaks becomes two.
//!
//! Like [`crate::images`], this works on the sanitizer's output (serializer
//! HTML: text is escaped, attribute values are double-quoted, only `<style>`
//! holds raw text). The body is read into a small tree whose depth is
//! capped, so hostile nesting cannot exhaust the stack.

use crate::images::{attributes_of, placeholder_at, tag_end};

/// The deepest nesting kept; tags of elements nested deeper are dropped and
/// their text and pictures stay in the element at this depth.
const MAX_DEPTH: usize = 200;

/// A declared image side of this many pixels or fewer makes a spacer.
const SPACER_PIXELS: f32 = 3.0;

/// The most characters of text a cell of a data table found by its shape
/// (rows of the same number of cells) may hold.
const SHORT_CELL: usize = 120;

/// The most characters of text a cell of a table with header cells may hold.
const SIMPLE_CELL: usize = 240;

/// The most characters of text an element may hold to keep the sender's
/// large or bold type; a longer one is body text set large, not a heading.
const EMPHASIS_TEXT: usize = 200;

/// A font size from this many pixels up is a heading.
const HEADING_PIXELS: f32 = 20.0;

/// The class of a block that was a cell of a layout table.
const CELL_CLASS: &str = "rimu-cell";

/// The class of text the sender made large.
const HEADING_CLASS: &str = "rimu-h";

/// The class of text the sender made bold.
pub(crate) const BOLD_CLASS: &str = "rimu-b";

/// Elements that never have a closing tag.
const VOID_ELEMENTS: &[&str] =
    &["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"];

/// Attributes dropped from every element (images keep `width` and `height`).
const DROPPED_ATTRIBUTES: &[&str] = &[
    "style",
    "bgcolor",
    "background",
    "align",
    "valign",
    "width",
    "height",
    "color",
    "face",
    "size",
    "border",
    "cellpadding",
    "cellspacing",
    "nowrap",
    "hspace",
    "vspace",
];

/// Elements kept even with nothing inside: line breaks, rules, and the
/// parts of a data table, whose empty cells hold the columns in place.
const KEPT_EMPTY: &[&str] = &["br", "hr", "wbr", "td", "th", "tr", "thead", "tbody", "tfoot", "col", "colgroup"];

/// Elements that show something by themselves, without text inside.
const CONTENT_ELEMENTS: &[&str] = &["img", "hr"];

/// Elements that make a table cell more than a cell of data.
const SECTION_ELEMENTS: &[&str] = &["table", "ul", "ol", "dl", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "pre"];

/// Characters that show nothing: white space and the invisible characters
/// preheaders are padded with.
const BLANK_CHARACTERS: &[char] = &[
    '\u{a0}', '\u{ad}', '\u{34f}', '\u{200b}', '\u{200c}', '\u{200d}', '\u{200e}', '\u{200f}', '\u{2007}', '\u{2060}',
    '\u{feff}',
];

/// One node of the body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Node {
    /// Escaped text, as the serializer wrote it.
    Text(String),
    /// An element.
    Element(Element),
    /// The placeholder of a blocked image, kept byte for byte.
    Placeholder(String),
}

/// An element with its attributes and children.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(crate) struct Element {
    /// Lower-case name.
    pub(crate) name: String,
    /// The attributes in order: lower-case name and unescaped value.
    pub(crate) attributes: Vec<(String, String)>,
    /// The children in order.
    pub(crate) children: Vec<Node>,
}

impl Element {
    /// The value of an attribute.
    ///
    /// Input: the lower-case name. Returns the unescaped value, if present.
    pub(crate) fn attribute(&self, name: &str) -> Option<&str> {
        self.attributes.iter().find(|(key, _)| key == name).map(|(_, value)| value.as_str())
    }

    /// Adds a class after the element's own classes.
    ///
    /// Input: the class. The `class` attribute is created when missing.
    pub(crate) fn add_class(&mut self, class: &str) {
        match self.attributes.iter_mut().find(|(key, _)| key == "class") {
            Some((_, value)) if value.split_ascii_whitespace().any(|own| own == class) => {}
            Some((_, value)) if value.trim().is_empty() => *value = class.to_string(),
            Some((_, value)) => {
                value.push(' ');
                value.push_str(class);
            }
            None => {
                // `class` goes first, where the serializer's own tags have it.
                self.attributes.insert(0, ("class".to_string(), class.to_string()));
            }
        }
    }
}

/// A selector of a rule that hides what it matches.
#[derive(Debug, PartialEq, Eq)]
struct HiddenSelector {
    /// The element it is limited to, lower-case; `None` for any.
    element: Option<String>,
    /// The class or id it asks for.
    name: SelectorName,
}

/// The class or id of a selector.
#[derive(Debug, PartialEq, Eq)]
enum SelectorName {
    /// A class. Case counts, as in the document of the sender's layout.
    Class(String),
    /// An id.
    Id(String),
}

impl HiddenSelector {
    /// Whether the selector matches an element.
    fn matches(&self, element: &Element) -> bool {
        self.element.as_ref().is_none_or(|name| *name == element.name)
            && match &self.name {
                SelectorName::Class(name) => element
                    .attribute("class")
                    .is_some_and(|classes| classes.split_ascii_whitespace().any(|class| class == name)),
                SelectorName::Id(name) => element.attribute("id").is_some_and(|id| id == name),
            }
    }
}

/// Simplifies a sanitized body.
///
/// Input: the sanitizer's output with trackers removed and blocked images
/// replaced by their placeholders. Returns the body without hidden text,
/// styles, presentation attributes, layout tables and spacer images, as the
/// module documentation describes; data tables, headings, lists, links,
/// images, quotes and preformatted text stay.
pub(crate) fn simplify(body: &str) -> String {
    let (nodes, css) = parse(body);
    let hidden = hidden_selectors(&css);
    let nodes = tidy_breaks(transform_all(nodes, &hidden));
    let mut out = String::with_capacity(body.len() / 2);
    write_nodes(&nodes, &mut out);
    out
}

/// Reads a sanitized body into a tree.
///
/// Input: the body. Returns the top-level nodes and the text of every
/// `<style>` element (the elements themselves make no nodes). Comments are
/// skipped, an unclosed element ends at the end of the body, an end tag
/// without its start tag is ignored, and elements nested deeper than
/// [`MAX_DEPTH`] lose their tags.
pub(crate) fn parse(body: &str) -> (Vec<Node>, String) {
    let lower = body.to_ascii_lowercase();
    let mut css = String::new();
    // The open elements, outermost first; the first entry collects the top level.
    let mut stack: Vec<Element> = vec![Element::default()];
    let mut cursor = 0;
    while cursor < body.len() {
        let Some(offset) = body[cursor..].find('<') else {
            push_text(&mut stack, &body[cursor..]);
            break;
        };
        let start = cursor + offset;
        push_text(&mut stack, &body[cursor..start]);
        let rest = &body[start..];
        if let Some(length) = placeholder_at(rest) {
            push_node(&mut stack, Node::Placeholder(rest[..length].to_string()));
            cursor = start + length;
            continue;
        }
        if rest.starts_with("<!--") {
            cursor = rest.find("-->").map_or(body.len(), |i| start + i + 3);
            continue;
        }
        let end = tag_end(body, start);
        if let Some(closing) = rest.strip_prefix("</") {
            let name = tag_name(closing);
            if let Some(depth) = stack.iter().rposition(|open| open.name == name).filter(|depth| *depth > 0) {
                while stack.len() > depth {
                    close_top(&mut stack);
                }
            }
            cursor = end;
            continue;
        }
        let name = tag_name(&rest[1..]);
        if name.is_empty() {
            // A stray `<`: text.
            push_text(&mut stack, "&lt;");
            cursor = start + 1;
            continue;
        }
        let tag = &body[start..end];
        if name == "style" {
            let close = lower[end..].find("</style").map_or(body.len(), |i| end + i);
            css.push_str(&body[end..close]);
            css.push('\n');
            cursor = tag_end(body, close);
            continue;
        }
        let attributes = attributes_of(tag).into_iter().map(|attribute| (attribute.name, attribute.value)).collect();
        let element = Element { name: name.clone(), attributes, children: Vec::new() };
        if VOID_ELEMENTS.contains(&name.as_str()) || tag.ends_with("/>") {
            push_node(&mut stack, Node::Element(element));
        } else if stack.len() <= MAX_DEPTH {
            stack.push(element);
        }
        cursor = end;
    }
    while stack.len() > 1 {
        close_top(&mut stack);
    }
    (stack.pop().map(|root| root.children).unwrap_or_default(), css)
}

/// The lower-case element name at the start of `after_angle` (the text
/// after `<` or `</`); empty when no name starts there.
fn tag_name(after_angle: &str) -> String {
    if !after_angle.starts_with(|c: char| c.is_ascii_alphabetic()) {
        return String::new();
    }
    after_angle.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '-').collect::<String>().to_ascii_lowercase()
}

/// Adds escaped text to the innermost open element; empty text adds nothing.
fn push_text(stack: &mut [Element], text: &str) {
    if !text.is_empty() {
        push_node(stack, Node::Text(text.to_string()));
    }
}

/// Adds a node to the innermost open element.
fn push_node(stack: &mut [Element], node: Node) {
    if let Some(open) = stack.last_mut() {
        open.children.push(node);
    }
}

/// Closes the innermost open element and adds it to its parent.
fn close_top(stack: &mut Vec<Element>) {
    if stack.len() > 1 {
        if let Some(closed) = stack.pop() {
            push_node(stack, Node::Element(closed));
        }
    }
}

/// What the rules of a stylesheet hide for every screen.
///
/// Input: the text of the mail's `<style>` elements. Only rules outside
/// `@media` and other at-rules count, and only selectors that are one class
/// or one id, with or without an element name before it (`.pre`, `div.pre`,
/// `#pre`). Returns the selectors.
fn hidden_selectors(css: &str) -> Vec<HiddenSelector> {
    let css = without_comments(css);
    let mut hidden = Vec::new();
    let mut rest = css.as_str();
    loop {
        let Some(open) = rest.find('{') else {
            return hidden;
        };
        let prelude = rest[..open].rsplit(';').next().unwrap_or_default().trim();
        let after = &rest[open + 1..];
        let close = block_end(after);
        let block = &after[..close];
        rest = after.get(close + 1..).unwrap_or_default();
        if prelude.starts_with('@') || !hides(&declarations(block), false) {
            continue;
        }
        for selector in prelude.split(',') {
            let selector = selector.trim();
            let named = selector.trim_start_matches(|c: char| c.is_ascii_alphanumeric());
            let is_name = |name: &str| {
                !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
            };
            let name = if let Some(class) = named.strip_prefix('.').filter(|name| is_name(name)) {
                SelectorName::Class(class.to_string())
            } else if let Some(id) = named.strip_prefix('#').filter(|name| is_name(name)) {
                SelectorName::Id(id.to_string())
            } else {
                continue;
            };
            let element = &selector[..selector.len() - named.len()];
            let element = (!element.is_empty()).then(|| element.to_ascii_lowercase());
            hidden.push(HiddenSelector { element, name });
        }
    }
}

/// CSS text with its `/* */` comments removed.
fn without_comments(css: &str) -> String {
    let mut out = String::with_capacity(css.len());
    let mut rest = css;
    while let Some(start) = rest.find("/*") {
        out.push_str(&rest[..start]);
        rest = rest[start + 2..].find("*/").map_or("", |end| &rest[start + 2 + end + 2..]);
    }
    out.push_str(rest);
    out
}

/// The index of the `}` that closes a block whose `{` was just read,
/// counting nested blocks; the length of the text when it is never closed.
fn block_end(after_open: &str) -> usize {
    let mut depth = 1usize;
    for (index, byte) in after_open.bytes().enumerate() {
        if byte == b'{' {
            depth += 1;
        } else if byte == b'}' {
            depth -= 1;
            if depth == 0 {
                return index;
            }
        }
    }
    after_open.len()
}

/// The declarations of a style: lower-case property and value, the value
/// without `!important`.
pub(crate) fn declarations(style: &str) -> Vec<(String, String)> {
    style
        .split(';')
        .filter_map(|declaration| declaration.split_once(':'))
        .map(|(property, value)| {
            let value = value.trim().to_ascii_lowercase();
            (property.trim().to_ascii_lowercase(), value.trim_end_matches("!important").trim().to_string())
        })
        .collect()
}

/// Whether a length is zero (`0`, `0px`, `0.0em`, `0%`).
fn is_zero(length: &str) -> bool {
    let number = length.trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '%').trim();
    number.parse::<f32>().is_ok_and(|n| n == 0.0)
}

/// A length in pixels: a plain number, `px`, or `pt` (a point is 4/3 px).
/// Other units give `None`.
fn pixels(length: &str) -> Option<f32> {
    let length = length.trim().to_ascii_lowercase();
    if let Some(points) = length.strip_suffix("pt") {
        return points.trim().parse::<f32>().ok().map(|n| n * 4.0 / 3.0);
    }
    length.strip_suffix("px").unwrap_or(&length).trim().parse::<f32>().ok()
}

/// Whether declarations hide an element.
///
/// Inputs: the declarations and whether a zero `font-size` counts (the
/// caller knows whether something inside sets a size of its own). Returns
/// `true` for `display:none`, `visibility:hidden`, `opacity:0`,
/// `mso-hide:all`, a zero height or width with `overflow:hidden`, and a
/// zero font size when it counts.
fn hides(declarations: &[(String, String)], zero_font_hides: bool) -> bool {
    let value =
        |property: &str| declarations.iter().rfind(|(name, _)| name == property).map(|(_, value)| value.as_str());
    let clipped = ["overflow", "overflow-x", "overflow-y"].iter().any(|property| value(property) == Some("hidden"));
    let no_room =
        ["height", "max-height", "width", "max-width"].iter().any(|property| value(property).is_some_and(is_zero));
    value("display") == Some("none")
        || value("visibility") == Some("hidden")
        || value("opacity").is_some_and(|opacity| opacity.parse::<f32>().is_ok_and(|n| n == 0.0))
        || value("mso-hide") == Some("all")
        || (clipped && no_room)
        || (zero_font_hides && value("font-size").is_some_and(is_zero))
}

/// Whether the sender hid an element.
///
/// Inputs: the element as parsed and what the stylesheets hide. Its own
/// `style` decides first; a zero font size hides it only when nothing inside
/// sets a size of its own or is a picture (a zero size on a wrapper only
/// removes the gaps between its children). A stylesheet rule that hides it
/// counts unless the element's own style sets `display` again.
fn is_hidden(element: &Element, hidden: &[HiddenSelector]) -> bool {
    let own = element.attribute("style").map(declarations).unwrap_or_default();
    if hides(&own, !sets_size_inside(&element.children)) {
        return true;
    }
    if own.iter().any(|(property, _)| property == "display") {
        return false;
    }
    hidden.iter().any(|selector| selector.matches(element))
}

/// Whether anything in these nodes sets a font size of its own or is a picture.
fn sets_size_inside(nodes: &[Node]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) => false,
        Node::Placeholder(_) => true,
        Node::Element(element) => {
            element.name == "img"
                || (element.name == "font" && element.attribute("size").is_some())
                || element.attribute("style").is_some_and(|style| {
                    declarations(style).iter().any(|(property, value)| property == "font-size" && !is_zero(value))
                })
                || sets_size_inside(&element.children)
        }
    })
}

/// Whether an image is a spacer: 3 px or less in either direction, by its
/// `width` and `height` attributes or its own style.
fn is_spacer(image: &Element) -> bool {
    let small = |length: &str| pixels(length).is_some_and(|n| n <= SPACER_PIXELS);
    let own = image.attribute("style").map(declarations).unwrap_or_default();
    ["width", "height"].iter().any(|side| {
        image.attribute(side).is_some_and(small) || own.iter().any(|(property, value)| property == side && small(value))
    })
}

/// Whether escaped text shows nothing.
fn is_blank(text: &str) -> bool {
    text.replace("&nbsp;", "").chars().all(|c| c.is_whitespace() || BLANK_CHARACTERS.contains(&c))
}

/// Whether nodes show anything: text that is not blank, a picture, a rule
/// or a placeholder, at any depth.
fn has_content(nodes: &[Node]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(text) => !is_blank(text),
        Node::Placeholder(_) => true,
        Node::Element(element) => CONTENT_ELEMENTS.contains(&element.name.as_str()) || has_content(&element.children),
    })
}

/// How many characters of text nodes hold, at any depth (a character
/// reference counts as written).
fn text_length(nodes: &[Node]) -> usize {
    nodes
        .iter()
        .map(|node| match node {
            Node::Text(text) => text.split_whitespace().map(|word| word.chars().count() + 1).sum(),
            Node::Placeholder(_) => 0,
            Node::Element(element) => text_length(&element.children),
        })
        .sum()
}

/// Whether any of these nodes, at any depth, is one of the named elements.
fn contains_element(nodes: &[Node], names: &[&str]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) | Node::Placeholder(_) => false,
        Node::Element(element) => names.contains(&element.name.as_str()) || contains_element(&element.children, names),
    })
}

/// Simplifies a list of sibling nodes.
///
/// Inputs: the nodes and what the stylesheets hide. Returns the nodes that
/// replace them, in order.
fn transform_all(nodes: Vec<Node>, hidden: &[HiddenSelector]) -> Vec<Node> {
    let mut out = Vec::with_capacity(nodes.len());
    for node in nodes {
        match node {
            Node::Text(_) | Node::Placeholder(_) => out.push(node),
            Node::Element(element) => out.extend(transform(element, hidden)),
        }
    }
    out
}

/// Simplifies one element.
///
/// Inputs: the element and what the stylesheets hide. Returns the nodes
/// that replace it: nothing for a hidden or empty element or a spacer
/// image, its children for an unwrapped one, blocks for a layout table,
/// otherwise the element without its presentation attributes.
fn transform(mut element: Element, hidden: &[HiddenSelector]) -> Vec<Node> {
    if is_hidden(&element, hidden) {
        return Vec::new();
    }
    if element.name == "img" {
        if is_spacer(&element) {
            return Vec::new();
        }
        element
            .attributes
            .retain(|(name, _)| !DROPPED_ATTRIBUTES.contains(&name.as_str()) || name == "width" || name == "height");
        return vec![Node::Element(element)];
    }
    let emphasis = Emphasis::of(&element);
    let bordered = element.attribute("border").and_then(pixels).is_some_and(|border| border > 0.0);
    element.children = transform_all(std::mem::take(&mut element.children), hidden);
    element.attributes.retain(|(name, _)| !DROPPED_ATTRIBUTES.contains(&name.as_str()));
    let is_heading = matches!(element.name.as_str(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6");
    // A heading has its own size, a link is a plain link (a button's size
    // and weight are its dress), and a long text is not a heading.
    let emphasis = if is_heading || element.name == "a" || text_length(&element.children) > EMPHASIS_TEXT {
        Emphasis::default()
    } else {
        emphasis
    };
    // Element names are an open set; every other element keeps its tag.
    match element.name.as_str() {
        "table" => return table(element, bordered),
        "font" => {
            if !emphasis.any() && element.attributes.is_empty() {
                return element.children;
            }
            element.name = "span".to_string();
        }
        "center" => element.name = "div".to_string(),
        _ => {}
    }
    if !KEPT_EMPTY.contains(&element.name.as_str()) && !has_content(&element.children) {
        return Vec::new();
    }
    emphasis.mark(&mut element);
    vec![Node::Element(element)]
}

/// The type emphasis the sender gave an element.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
struct Emphasis {
    /// The text is set large (20 px or more, or `<font size>` 5 or more).
    large: bool,
    /// The text is set bold.
    bold: bool,
}

impl Emphasis {
    /// Reads the emphasis from an element's own `style` (and `size`, for
    /// `<font>`), before those are dropped.
    fn of(element: &Element) -> Emphasis {
        let own = element.attribute("style").map(declarations).unwrap_or_default();
        let value = |property: &str| own.iter().rfind(|(name, _)| name == property).map(|(_, value)| value.as_str());
        let font_size = element.name == "font"
            && element.attribute("size").and_then(|size| size.trim().parse::<i32>().ok()).is_some_and(|n| n >= 5);
        Emphasis {
            large: font_size || value("font-size").and_then(pixels).is_some_and(|size| size >= HEADING_PIXELS),
            bold: value("font-weight").is_some_and(|weight| {
                matches!(weight, "bold" | "bolder") || weight.parse::<f32>().is_ok_and(|n| n >= 600.0)
            }),
        }
    }

    /// Whether there is any emphasis to keep.
    fn any(self) -> bool {
        self.large || self.bold
    }

    /// Writes the emphasis onto an element as the classes the base style draws.
    fn mark(self, element: &mut Element) {
        if self.large {
            element.add_class(HEADING_CLASS);
        }
        if self.bold {
            element.add_class(BOLD_CLASS);
        }
    }
}

/// The rows of a table: its `<tr>` children and those of its sections.
fn rows(table: &Element) -> Vec<&Element> {
    let mut out = Vec::new();
    for child in &table.children {
        let Node::Element(child) = child else {
            continue;
        };
        if child.name == "tr" {
            out.push(child);
        } else if matches!(child.name.as_str(), "thead" | "tbody" | "tfoot") {
            out.extend(child.children.iter().filter_map(|row| match row {
                Node::Element(row) if row.name == "tr" => Some(row),
                Node::Element(_) | Node::Text(_) | Node::Placeholder(_) => None,
            }));
        }
    }
    out
}

/// The cells of a row: its `<td>` and `<th>` children.
fn cells(row: &Element) -> Vec<&Element> {
    row.children
        .iter()
        .filter_map(|cell| match cell {
            Node::Element(cell) if cell.name == "td" || cell.name == "th" => Some(cell),
            Node::Element(_) | Node::Text(_) | Node::Placeholder(_) => None,
        })
        .collect()
}

/// Whether a table holds data rather than laying the mail out.
///
/// Inputs: the table with its children already simplified, and whether it
/// declared a border. A bordered table is data. So is one with header cells
/// whose cells hold no sections (tables, lists, headings, blocks that were
/// layout cells) and little text, and one with two or more rows that all
/// have the same number, two or more, of short plain cells, at least two of
/// those rows with something in two cells.
fn is_data_table(table: &Element, bordered: bool) -> bool {
    let rows: Vec<Vec<&Element>> = rows(table).into_iter().map(cells).filter(|cells| !cells.is_empty()).collect();
    if rows.is_empty() {
        return false;
    }
    if bordered {
        return true;
    }
    let plain = |cell: &&Element, limit: usize| {
        !contains_element(&cell.children, SECTION_ELEMENTS)
            && !contains_class(&cell.children, CELL_CLASS)
            && text_length(&cell.children) <= limit
    };
    let has_headers = rows.iter().flatten().any(|cell| cell.name == "th");
    if has_headers {
        return rows.iter().flatten().all(|cell| plain(cell, SIMPLE_CELL));
    }
    let shown: Vec<&Vec<&Element>> =
        rows.iter().filter(|cells| cells.iter().any(|cell| has_content(&cell.children))).collect();
    let width = |cells: &Vec<&Element>| -> usize {
        cells
            .iter()
            .map(|cell| {
                cell.attribute("colspan").and_then(|span| span.trim().parse::<usize>().ok()).unwrap_or(1).max(1)
            })
            .sum()
    };
    let columns = shown.first().map_or(0, |cells| width(cells));
    let filled_rows =
        shown.iter().filter(|cells| cells.iter().filter(|cell| has_content(&cell.children)).count() >= 2).count();
    shown.len() >= 2
        && columns >= 2
        && filled_rows >= 2
        && shown.iter().all(|cells| width(cells) == columns)
        && shown.iter().copied().flatten().all(|cell| plain(cell, SHORT_CELL))
}

/// Whether any of these nodes, at any depth, has a class.
fn contains_class(nodes: &[Node], class: &str) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) | Node::Placeholder(_) => false,
        Node::Element(element) => {
            element.attribute("class").is_some_and(|classes| classes.split_ascii_whitespace().any(|own| own == class))
                || contains_class(&element.children, class)
        }
    })
}

/// Simplifies a table whose children are already simplified.
///
/// Inputs: the table without its presentation attributes, and whether it
/// declared a border. A data table is returned as a table, without the
/// white space between its rows and cells. A layout table is returned as
/// its cells in reading order, each with something to show as a
/// `<div class="rimu-cell">` (a cell that only holds other blocks gives
/// those blocks); its caption becomes a block too.
fn table(mut table: Element, bordered: bool) -> Vec<Node> {
    if is_data_table(&table, bordered) {
        strip_table_whitespace(&mut table);
        return vec![Node::Element(table)];
    }
    let mut out = Vec::new();
    let mut parts: Vec<Node> = std::mem::take(&mut table.children);
    parts.reverse();
    // Walk the table's parts in document order; sections and rows give their children.
    while let Some(part) = parts.pop() {
        let Node::Element(mut part) = part else {
            continue;
        };
        // Element names are an open set: anything that is not a part of a
        // table (the parser moves such things out) is kept as it is.
        match part.name.as_str() {
            "thead" | "tbody" | "tfoot" | "tr" => parts.extend(std::mem::take(&mut part.children).into_iter().rev()),
            "td" | "th" | "caption" => {
                if !has_content(&part.children) {
                    continue;
                }
                let only_blocks = part.attributes.iter().all(|(name, _)| name == "colspan" || name == "rowspan")
                    && part.children.iter().all(|child| match child {
                        Node::Text(text) => is_blank(text),
                        Node::Placeholder(_) => false,
                        Node::Element(child) => {
                            child.name == "table"
                                || child
                                    .attribute("class")
                                    .is_some_and(|c| c.split_ascii_whitespace().any(|own| own == CELL_CLASS))
                        }
                    });
                if only_blocks {
                    out.extend(part.children.into_iter().filter(|child| !matches!(child, Node::Text(_))));
                    continue;
                }
                part.name = "div".to_string();
                part.attributes.retain(|(name, _)| name != "colspan" && name != "rowspan");
                let emphasis: Vec<String> = [HEADING_CLASS, BOLD_CLASS]
                    .iter()
                    .filter(|class| {
                        part.attribute("class").is_some_and(|c| c.split_ascii_whitespace().any(|own| own == **class))
                    })
                    .map(|class| class.to_string())
                    .collect();
                // The cell's class goes before the emphasis the cell was given.
                if let Some((_, classes)) = part.attributes.iter_mut().find(|(name, _)| name == "class") {
                    *classes = classes
                        .split_ascii_whitespace()
                        .filter(|own| *own != HEADING_CLASS && *own != BOLD_CLASS)
                        .collect::<Vec<_>>()
                        .join(" ");
                }
                part.add_class(CELL_CLASS);
                emphasis.iter().for_each(|class| part.add_class(class));
                out.push(Node::Element(part));
            }
            "colgroup" | "col" => {}
            _ => out.push(Node::Element(part)),
        }
    }
    out
}

/// Removes the white space between the rows and cells of a data table.
fn strip_table_whitespace(table: &mut Element) {
    table.children.retain(|child| !matches!(child, Node::Text(text) if is_blank(text)));
    for child in &mut table.children {
        if let Node::Element(child) = child {
            if matches!(child.name.as_str(), "thead" | "tbody" | "tfoot" | "tr" | "colgroup") {
                strip_table_whitespace(child);
            }
        }
    }
}

/// Makes every run of more than two line breaks two, at any depth.
///
/// Input: the simplified nodes. White space between the breaks of a run
/// does not end it. Returns the nodes.
fn tidy_breaks(nodes: Vec<Node>) -> Vec<Node> {
    let mut out: Vec<Node> = Vec::with_capacity(nodes.len());
    let mut run = 0usize;
    for node in nodes {
        match node {
            Node::Text(text) => {
                if !is_blank(&text) {
                    run = 0;
                }
                out.push(Node::Text(text));
            }
            Node::Placeholder(_) => {
                run = 0;
                out.push(node);
            }
            Node::Element(mut element) => {
                if element.name == "br" {
                    run += 1;
                    if run > 2 {
                        continue;
                    }
                } else {
                    run = 0;
                    element.children = tidy_breaks(std::mem::take(&mut element.children));
                }
                out.push(Node::Element(element));
            }
        }
    }
    out
}

/// Writes nodes as serializer HTML.
///
/// Inputs: the nodes and the text to add to. Attribute values are escaped
/// the way [`attributes_of`] reads them back.
pub(crate) fn write_nodes(nodes: &[Node], out: &mut String) {
    for node in nodes {
        match node {
            Node::Text(text) | Node::Placeholder(text) => out.push_str(text),
            Node::Element(element) => {
                out.push('<');
                out.push_str(&element.name);
                for (name, value) in &element.attributes {
                    out.push(' ');
                    out.push_str(name);
                    out.push_str("=\"");
                    for c in value.chars() {
                        match c {
                            '&' => out.push_str("&amp;"),
                            '"' => out.push_str("&quot;"),
                            '<' => out.push_str("&lt;"),
                            '>' => out.push_str("&gt;"),
                            '\u{a0}' => out.push_str("&nbsp;"),
                            other => out.push(other),
                        }
                    }
                    out.push('"');
                }
                out.push('>');
                if !VOID_ELEMENTS.contains(&element.name.as_str()) {
                    write_nodes(&element.children, out);
                    out.push_str("</");
                    out.push_str(&element.name);
                    out.push('>');
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_body_is_read_and_written_back_unchanged() {
        for body in [
            "<p class=\"a\" id=\"b\">One <a href=\"https://x.example/?a=1&amp;b=2\" rel=\"noopener noreferrer\">link</a><br>two</p>",
            "<ul><li>a &amp; b</li><li>&lt;c&gt;</li></ul><img src=\"rimu-cid:x\" alt=\"a &quot;b&quot;\">",
            "text only",
            "",
        ] {
            let (nodes, css) = parse(body);
            let mut out = String::new();
            write_nodes(&nodes, &mut out);
            assert_eq!(out, body);
            assert!(css.is_empty());
        }
    }

    #[test]
    fn style_text_is_collected_and_makes_no_nodes() {
        let (nodes, css) = parse("<style>.a{display:none} /* <p>x</p> */</style><p>x</p><style>.b{}</style>");
        assert_eq!(nodes.len(), 1);
        assert!(css.contains(".a{display:none}") && css.contains(".b{}"));
    }

    #[test]
    fn nesting_is_capped() {
        let body = format!("{}x{}", "<div>".repeat(MAX_DEPTH + 50), "</div>".repeat(MAX_DEPTH + 50));
        let (nodes, _) = parse(&body);
        let mut depth = 0;
        let mut level = &nodes;
        while let Some(Node::Element(element)) = level.first() {
            depth += 1;
            level = &element.children;
        }
        assert_eq!(depth, MAX_DEPTH);
        assert_eq!(level, &vec![Node::Text("x".to_string())]);
    }

    #[test]
    fn stylesheet_rules_that_hide_are_read_outside_media_rules_only() {
        let css = "/* .no{display:none} */ .a, div.b , #c { display : NONE !important }\n\
                   @media (max-width:600px){ .d{display:none} .e{color:red} }\n\
                   .f{color:red} td .g{display:none} .h{max-height:0;overflow:hidden} @import url(x); .i{visibility:hidden}";
        let hidden = hidden_selectors(css);
        let class = |element: Option<&str>, name: &str| HiddenSelector {
            element: element.map(str::to_string),
            name: SelectorName::Class(name.to_string()),
        };
        let id = HiddenSelector { element: None, name: SelectorName::Id("c".to_string()) };
        assert_eq!(hidden, [class(None, "a"), class(Some("div"), "b"), id, class(None, "h"), class(None, "i")]);
        assert_eq!(hidden_selectors(".a{display:none"), [class(None, "a")]);
    }

    #[test]
    fn a_rule_for_one_element_hides_no_other() {
        let css = "<style>DIV.message, div#top { display: none }</style>";
        for (body, shown) in [
            ("<p class=\"message\">Hello</p>", true),
            ("<p id=\"top\">Hello</p>", true),
            ("<div class=\"Message\">Hello</div>", true),
            ("<div class=\"note message\">Hello</div>", false),
            ("<div id=\"top\">Hello</div>", false),
        ] {
            assert_eq!(simplify(&format!("{css}{body}")).contains("Hello"), shown, "{body}");
        }
    }

    #[test]
    fn lengths() {
        for zero in ["0", "0px", "0.0em", "0%", "0pt"] {
            assert!(is_zero(zero), "{zero}");
        }
        for not_zero in ["1px", "auto", "", "10%"] {
            assert!(!is_zero(not_zero), "{not_zero}");
        }
        assert_eq!(
            (pixels("20"), pixels(" 20PX "), pixels("15pt"), pixels("2em"), pixels("50%")),
            (Some(20.0), Some(20.0), Some(20.0), None, None)
        );
    }

    #[test]
    fn blank_text_is_white_space_and_invisible_padding() {
        assert!(is_blank(" \n&nbsp;\u{200c}\u{34f}\u{feff}&nbsp;"));
        assert!(!is_blank("&nbsp;a"));
        assert!(!is_blank("&amp;"));
    }
}
