//! Pasting into a Markdown draft: HTML from the clipboard that holds a table
//! becomes Markdown, the table as a pipe table.
//!
//! [`pasted_tables_markdown`] reads only structure and text:
//!
//! * The clipboard's HTML goes through an allow-list of its own first (the
//!   parts of a table, blocks and line breaks, `colspan` and `rowspan`), so
//!   scripts, styles and comments are gone and what is left is the
//!   serializer's well-formed HTML, which [`crate::simplify::parse`] reads.
//! * A table is data when it has two or more columns, no table inside a
//!   cell and no cell with more than [`LONGEST_CELL`] characters. Any other
//!   table lays a page out: its cells are read as blocks of text, and a data
//!   table inside one is still found.
//! * A data table becomes a pipe table with its columns padded to line up
//!   in a monospaced font. Pipe tables have one header row and no merged
//!   cells, so merged cells are flattened: header rows are joined into one
//!   (a group header is written before each header under it), and a body
//!   cell that spans is written once, in its first place.
//! * A cell is one line: white space is collapsed, `|` is escaped and a line
//!   break becomes `<br>`, which [`crate::markdown`] renders as a break
//!   inside a table.
//! * Text outside tables stays plain text: paragraphs a blank line apart,
//!   the lines of a block one under another.

use std::collections::{HashMap, HashSet};

use ammonia::Builder;

use crate::simplify::{parse, Element, Node};

/// The most characters of text a cell of a data table may hold; a table
/// with a longer cell is read as layout.
const LONGEST_CELL: usize = 500;

/// The most columns of a table that are written; cells beyond are dropped.
const MAX_COLUMNS: usize = 64;

/// The widest a column is padded to; a longer cell makes only its own row longer.
const MAX_PADDING: usize = 40;

/// The narrowest a column is: the three dashes of its separator.
const MIN_WIDTH: usize = 3;

/// What a line break inside a cell is written as.
pub(crate) const CELL_BREAK: &str = "<br>";

/// Elements kept from the clipboard's HTML. Everything else loses its tags
/// and keeps its text (scripts, styles and titles lose that too).
const KEPT_TAGS: &[&str] = &[
    "table",
    "thead",
    "tbody",
    "tfoot",
    "tr",
    "td",
    "th",
    "caption",
    "br",
    "p",
    "div",
    "ul",
    "ol",
    "li",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "blockquote",
    "pre",
];

/// Elements that end the paragraph before them and start a new one after.
const PARAGRAPHS: &[&str] = &["p", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "table"];

/// Elements whose text is on lines of its own, without a blank line around.
const LINES: &[&str] = &["div", "li", "tr", "td", "th", "caption", "thead", "tbody", "tfoot"];

/// Markdown for pasted HTML that holds a table.
///
/// Input: the HTML a pasteboard offers (a fragment or a whole document, from
/// a mail, a web page or a spreadsheet; it is not trusted). Returns the
/// content as Markdown, every data table as a pipe table and the text around
/// them as plain text, ending with a line feed; `None` when the HTML has no
/// data table, so the caller pastes the plain text as before.
pub fn pasted_tables_markdown(html: &str) -> Option<String> {
    let clean = sanitizer().clean(html).to_string();
    let (nodes, _) = parse(&clean);
    let mut writer = Writer::default();
    writer.nodes(&nodes);
    writer.finish()
}

/// The allow-list pasted HTML is read through: [`KEPT_TAGS`] with `colspan`
/// and `rowspan` on cells, and nothing else.
fn sanitizer() -> Builder<'static> {
    let mut builder = Builder::default();
    builder.tags(KEPT_TAGS.iter().copied().collect());
    builder.add_clean_content_tags(["title"]);
    builder.generic_attributes(HashSet::new());
    let spans: HashSet<&'static str> = ["colspan", "rowspan"].into_iter().collect();
    builder.tag_attributes(HashMap::from([("td", spans.clone()), ("th", spans)]));
    builder.link_rel(None);
    builder
}

/// Collects the Markdown of a pasted fragment block by block.
#[derive(Debug, Default)]
struct Writer {
    /// The finished blocks, in order; a blank line goes between them.
    blocks: Vec<String>,
    /// The text of the block being read; `\n` is a line break in it.
    open: String,
    /// Whether a data table was written.
    found_table: bool,
}

impl Writer {
    /// Reads nodes in document order.
    ///
    /// Input: the nodes. Text joins the open block, a data table becomes a
    /// block of its own, and block elements start and end lines or
    /// paragraphs ([`LINES`], [`PARAGRAPHS`]).
    fn nodes(&mut self, nodes: &[Node]) {
        for node in nodes {
            match node {
                Node::Text(text) => push_text(&mut self.open, text),
                // The placeholder of a blocked image: this allow-list keeps none.
                Node::Placeholder(_) => {}
                Node::Element(element) => self.element(element),
            }
        }
    }

    /// Reads one element; see [`Writer::nodes`].
    fn element(&mut self, element: &Element) {
        let name = element.name.as_str();
        if name == "br" {
            self.open.push('\n');
        } else if name == "table" && is_data_table(element) {
            self.end_paragraph();
            self.blocks.push(pipe_table(&grid_of(element, &cell_text)));
            self.found_table = true;
        } else if PARAGRAPHS.contains(&name) {
            self.end_paragraph();
            self.nodes(&element.children);
            self.end_paragraph();
        } else if LINES.contains(&name) {
            end_line(&mut self.open);
            self.nodes(&element.children);
            end_line(&mut self.open);
        } else {
            // Element names are an open set: anything else is inline, read for its text.
            self.nodes(&element.children);
        }
    }

    /// Closes the open block: its lines trimmed, empty ones dropped.
    fn end_paragraph(&mut self) {
        let lines = text_lines(&std::mem::take(&mut self.open));
        if !lines.is_empty() {
            self.blocks.push(lines.join("\n"));
        }
    }

    /// The Markdown read so far.
    ///
    /// Returns the blocks a blank line apart with a line feed at the end, or
    /// `None` when no data table was among them.
    fn finish(mut self) -> Option<String> {
        self.end_paragraph();
        self.found_table.then(|| format!("{}\n", self.blocks.join("\n\n")))
    }
}

/// Adds the serializer's escaped text to a block: character references are
/// read and every white-space character, a no-break space too, is a space.
fn push_text(open: &mut String, escaped: &str) {
    let text = escaped
        .replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&amp;", "&");
    open.extend(text.chars().map(|c| if c.is_whitespace() || c == '\u{a0}' { ' ' } else { c }));
}

/// Ends the line being read in a block, unless it is empty or ended already.
fn end_line(open: &mut String) {
    if !open.is_empty() && !open.ends_with('\n') {
        open.push('\n');
    }
}

/// The lines of a block's text: runs of spaces are one space, the ends are
/// trimmed and empty lines are dropped.
fn text_lines(open: &str) -> Vec<String> {
    open.split('\n')
        .map(|line| line.split(' ').filter(|word| !word.is_empty()).collect::<Vec<_>>().join(" "))
        .filter(|line| !line.is_empty())
        .collect()
}

/// Writes a cell's text on one line.
type CellText<'a> = dyn Fn(&Element) -> String + 'a;

/// One cell of a table as written in its row.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Cell {
    /// The text on one line, ready for a pipe table.
    text: String,
    /// How many columns it covers, at least one.
    columns: usize,
    /// How many rows it covers, at least one.
    rows: usize,
    /// Whether it is a header cell (`th`).
    header: bool,
}

/// One row of a table with at least one cell.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Row {
    /// The cells in order.
    cells: Vec<Cell>,
    /// Whether the row is inside `thead`.
    in_head: bool,
}

/// One place of a table's grid.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct Slot {
    /// The text of the cell that starts in this row, in each column it
    /// covers; empty in the rows a spanning cell reaches down into.
    text: String,
    /// Whether this is the first column of that cell.
    first: bool,
    /// Whether a cell covers the place.
    taken: bool,
}

/// A table laid out on a grid, every row with the same number of places.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Grid {
    /// The places, row by row.
    slots: Vec<Vec<Slot>>,
    /// How many leading rows are header rows, at least one.
    header_rows: usize,
}

/// The rows of a table that have cells: its `tr` children and those of its sections.
///
/// Inputs: the table and what writes a cell's text on one line.
fn rows_of(table: &Element, text: &CellText<'_>) -> Vec<Row> {
    let mut rows = Vec::new();
    for child in &table.children {
        let Node::Element(child) = child else {
            continue;
        };
        if child.name == "tr" {
            rows.push(row_of(child, false, text));
        } else if matches!(child.name.as_str(), "thead" | "tbody" | "tfoot") {
            let in_head = child.name == "thead";
            rows.extend(child.children.iter().filter_map(|row| match row {
                Node::Element(row) if row.name == "tr" => Some(row_of(row, in_head, text)),
                Node::Element(_) | Node::Text(_) | Node::Placeholder(_) => None,
            }));
        }
    }
    rows.retain(|row| !row.cells.is_empty());
    rows
}

/// One row: its `td` and `th` children.
///
/// Inputs: the `tr` element, whether it is inside `thead` and what writes a
/// cell's text on one line.
fn row_of(row: &Element, in_head: bool, text: &CellText<'_>) -> Row {
    let span = |cell: &Element, name: &str| {
        cell.attribute(name).and_then(|value| value.trim().parse::<usize>().ok()).unwrap_or(1).max(1)
    };
    let cells = row
        .children
        .iter()
        .filter_map(|cell| match cell {
            Node::Element(cell) if cell.name == "td" || cell.name == "th" => Some(Cell {
                text: text(cell),
                columns: span(cell, "colspan"),
                rows: span(cell, "rowspan"),
                header: cell.name == "th",
            }),
            Node::Element(_) | Node::Text(_) | Node::Placeholder(_) => None,
        })
        .collect();
    Row { cells, in_head }
}

/// The text of a cell on one line: its lines joined by [`CELL_BREAK`], with
/// `|` escaped so it does not end the cell.
fn cell_text(cell: &Element) -> String {
    let mut open = String::new();
    cell_lines(&cell.children, &mut open);
    text_lines(&open).join(CELL_BREAK).replace('|', "\\|")
}

/// Reads the text under a cell into `open`, `\n` between its lines: a line
/// break, and the start and end of every block inside the cell.
fn cell_lines(nodes: &[Node], open: &mut String) {
    for node in nodes {
        match node {
            Node::Text(text) => push_text(open, text),
            Node::Placeholder(_) => {}
            Node::Element(element) if element.name == "br" => open.push('\n'),
            Node::Element(element) => {
                let block = PARAGRAPHS.contains(&element.name.as_str()) || LINES.contains(&element.name.as_str());
                if block {
                    end_line(open);
                }
                cell_lines(&element.children, open);
                if block {
                    end_line(open);
                }
            }
        }
    }
}

/// Whether any of these nodes, at any depth, is a table.
fn contains_table(nodes: &[Node]) -> bool {
    nodes.iter().any(|node| match node {
        Node::Text(_) | Node::Placeholder(_) => false,
        Node::Element(element) => element.name == "table" || contains_table(&element.children),
    })
}

/// Whether a table holds data rather than laying a page out.
///
/// Input: the table. It is data when a row covers two or more columns, no
/// cell holds a table and no cell holds more than [`LONGEST_CELL`] characters.
pub(crate) fn is_data_table(table: &Element) -> bool {
    if table.children.iter().any(|part| match part {
        Node::Element(part) => contains_table(&part.children),
        Node::Text(_) | Node::Placeholder(_) => false,
    }) {
        return false;
    }
    let rows = rows_of(table, &cell_text);
    let widest = rows.iter().map(|row| row.cells.iter().map(|cell| cell.columns).sum::<usize>()).max().unwrap_or(0);
    widest >= 2 && rows.iter().flat_map(|row| &row.cells).all(|cell| cell.text.chars().count() <= LONGEST_CELL)
}

/// Lays a table out on a grid.
///
/// Inputs: a data table and what writes a cell's text on one line, `|`
/// escaped. A cell takes the first free places of its row, as
/// many as it covers (at most [`MAX_COLUMNS`] columns in all), and keeps the
/// places under it for the rows it reaches into; rows are filled up to the
/// widest. Returns the grid and how many of its rows are header rows (see
/// [`header_rows`]).
pub(crate) fn grid_of(table: &Element, text: &CellText<'_>) -> Grid {
    let rows = rows_of(table, text);
    let mut slots: Vec<Vec<Slot>> = vec![Vec::new(); rows.len()];
    for (at, row) in rows.iter().enumerate() {
        let mut column = 0;
        for cell in &row.cells {
            while slots[at].get(column).is_some_and(|slot| slot.taken) {
                column += 1;
            }
            let end = (column + cell.columns).min(MAX_COLUMNS);
            let reach = cell.rows.min(rows.len() - at);
            for (down, line) in slots[at..at + reach].iter_mut().enumerate() {
                if line.len() < end {
                    line.resize(end, Slot::default());
                }
                for (across, slot) in line[column.min(end)..end].iter_mut().enumerate() {
                    let text = if down == 0 { cell.text.clone() } else { String::new() };
                    *slot = Slot { text, first: across == 0, taken: true };
                }
            }
            column = end;
        }
    }
    let width = slots.iter().map(Vec::len).max().unwrap_or(0);
    for line in &mut slots {
        line.resize(width, Slot::default());
    }
    Grid { header_rows: header_rows(&rows, width), slots }
}

/// How many leading rows of a table are header rows.
///
/// Inputs: the rows and the number of columns. The leading rows inside
/// `thead` or made of `th` cells only are header rows. So are the rows of a
/// grouped header, which need no marking: when a cell of the first row
/// covers several columns but not all of them, the header is two rows, or
/// as many as the tallest cell of the first row covers. Returns at least
/// one (a pipe table always has a header row) and at most the row count.
fn header_rows(rows: &[Row], width: usize) -> usize {
    let marked = rows.iter().take_while(|row| row.in_head || row.cells.iter().all(|cell| cell.header)).count();
    let first: &[Cell] = rows.first().map_or(&[], |row| &row.cells);
    let grouped = if first.iter().any(|cell| cell.columns > 1 && cell.columns < width) {
        first.iter().map(|cell| cell.rows).max().unwrap_or(1).max(2)
    } else {
        1
    };
    marked.max(grouped).max(1).min(rows.len().max(1))
}

/// The header cells of a grid, one for each column.
///
/// Input: the grid. One header row is written as it is. Several are joined
/// column by column with a space, and there a cell covering several columns
/// is written in each of them, so each header keeps its group.
fn header_cells(grid: &Grid) -> Vec<String> {
    let width = grid.slots.first().map_or(0, Vec::len);
    let head = &grid.slots[..grid.header_rows.min(grid.slots.len())];
    (0..width)
        .map(|column| {
            head.iter()
                .map(|line| &line[column])
                .filter(|slot| !slot.text.is_empty() && (slot.first || head.len() > 1))
                .map(|slot| slot.text.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect()
}

/// Writes a grid as a pipe table.
///
/// Input: the grid. Returns the header row, the separator row and one row
/// for each body row, without a line feed at the end; every column is
/// padded to its longest cell, at most [`MAX_PADDING`].
pub(crate) fn pipe_table(grid: &Grid) -> String {
    let mut lines: Vec<Vec<String>> = vec![header_cells(grid)];
    for line in grid.slots.iter().skip(grid.header_rows) {
        lines.push(line.iter().map(|slot| if slot.first { slot.text.clone() } else { String::new() }).collect());
    }
    let width = lines[0].len();
    let widths: Vec<usize> = (0..width)
        .map(|column| {
            let longest = lines.iter().map(|line| line[column].chars().count()).max().unwrap_or(0);
            longest.clamp(MIN_WIDTH, MAX_PADDING)
        })
        .collect();
    let write = |cells: &[String]| {
        let padded: Vec<String> = cells
            .iter()
            .zip(&widths)
            .map(|(cell, width)| format!("{cell}{}", " ".repeat(width.saturating_sub(cell.chars().count()))))
            .collect();
        format!("| {} |", padded.join(" | "))
    };
    let separator: Vec<String> = widths.iter().map(|width| "-".repeat(*width)).collect();
    let mut out = vec![write(&lines[0]), write(&separator)];
    out.extend(lines[1..].iter().map(|line| write(line)));
    out.join("\n")
}
