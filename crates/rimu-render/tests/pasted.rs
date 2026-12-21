//! Pasting HTML that holds a table: the table becomes a Markdown table.

use rimu_render::{markdown_to_email, pasted_tables_markdown};

/// A plain table becomes a pipe table whose columns line up in the source;
/// the first row is the header.
#[test]
fn a_table_becomes_an_aligned_pipe_table() {
    let html = "<table><tr><td>Name</td><td>Qty</td></tr><tr><td>Apples</td><td>12</td></tr></table>";
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("| Name   | Qty |\n| ------ | --- |\n| Apples | 12  |\n")
    );
}

/// Without a table there is nothing to convert: the caller pastes plain text.
#[test]
fn html_without_a_table_is_left_to_plain_paste() {
    assert_eq!(pasted_tables_markdown("<p>Hello <b>there</b></p>"), None);
    assert_eq!(pasted_tables_markdown(""), None);
    assert_eq!(pasted_tables_markdown("just text"), None);
}

/// A table that lays a page out is not data: one column, a table inside a
/// cell, or a cell that holds an article's worth of text.
#[test]
fn layout_tables_are_not_converted() {
    assert_eq!(pasted_tables_markdown("<table><tr><td>One</td></tr><tr><td>Two</td></tr></table>"), None);
    let long = "word ".repeat(200);
    assert_eq!(pasted_tables_markdown(&format!("<table><tr><td>Menu</td><td>{long}</td></tr></table>")), None);
}

/// A data table inside a layout table is still found, and the text around
/// it stays text.
#[test]
fn a_data_table_inside_a_layout_table_is_converted() {
    let html = "<table><tr><td><p>Intro</p><table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table></td></tr></table>";
    assert_eq!(pasted_tables_markdown(html).as_deref(), Some("Intro\n\n| a   | b   |\n| --- | --- |\n| 1   | 2   |\n"));
}

/// Header cells that span are flattened: a group header over two columns is
/// written before each of their own headers, and a header two rows high is
/// written once.
#[test]
fn a_grouped_header_is_flattened_into_one_row() {
    let html = concat!(
        "<table>",
        "<tr><td rowspan=\"2\">Intangible asset:</td><td colspan=\"2\">Nov-26</td></tr>",
        "<tr><td>Personnel</td><td>%</td></tr>",
        "<tr><td>IOT Devices</td><td>B</td><td>100%</td></tr>",
        "<tr><td>4G Pod</td><td>A</td><td></td></tr>",
        "</table>",
    );
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some(concat!(
            "| Intangible asset: | Nov-26 Personnel | Nov-26 % |\n",
            "| ----------------- | ---------------- | -------- |\n",
            "| IOT Devices       | B                | 100%     |\n",
            "| 4G Pod            | A                |          |\n",
        ))
    );
}

/// Header rows marked as such (`th` cells or `thead`) are merged the same way.
#[test]
fn marked_header_rows_are_merged() {
    let html = concat!(
        "<table><thead><tr><th></th><th colspan=\"2\">2026</th></tr>",
        "<tr><th>Item</th><th>Q1</th><th>Q2</th></tr></thead>",
        "<tbody><tr><td>Rent</td><td>1</td><td>2</td></tr></tbody></table>",
    );
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("| Item | 2026 Q1 | 2026 Q2 |\n| ---- | ------- | ------- |\n| Rent | 1       | 2       |\n")
    );
}

/// A spanning cell in the body is written once, in its first place, and a
/// first column that spans rows does not turn those rows into a header.
#[test]
fn spanning_body_cells_are_written_once() {
    let html = concat!(
        "<table><tr><td rowspan=\"2\">Fruit</td><td>Apple</td></tr>",
        "<tr><td>Pear</td></tr>",
        "<tr><td colspan=\"2\">Total</td></tr></table>",
    );
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("| Fruit | Apple |\n| ----- | ----- |\n|       | Pear  |\n| Total |       |\n")
    );
}

/// A cell's text is one line: white space is collapsed, a pipe is escaped,
/// character references are read, and a line break inside it is `<br>`.
#[test]
fn cell_text_is_made_safe_for_a_pipe_table() {
    let html = "<table><tr><td>a | b</td><td> x&nbsp;&amp;\n   y </td></tr><tr><td><p>one</p><p>two</p></td><td>l1<br>l2</td></tr></table>";
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("| a \\| b     | x & y    |\n| ---------- | -------- |\n| one<br>two | l1<br>l2 |\n")
    );
}

/// Rows with fewer cells than the widest are filled up.
#[test]
fn short_rows_are_filled_with_empty_cells() {
    let html = "<table><tr><td>a</td><td>b</td><td>c</td></tr><tr><td>1</td></tr></table>";
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("| a   | b   | c   |\n| --- | --- | --- |\n| 1   |     |     |\n")
    );
}

/// What a spreadsheet puts on the clipboard: a whole document with styles,
/// comments and column elements around the table. Only the table's text is kept.
#[test]
fn a_spreadsheet_document_gives_only_its_table() {
    let html = concat!(
        "<html><head><title>Sheet</title><style>td{color:red}</style></head><body>",
        "<!--StartFragment--><table border=0><col width=64><col width=64>",
        "<tr height=20><td class=xl65 style='color:red'><b>A</b></td><td align=right>1</td></tr>",
        "<tr><td>B</td><td>2</td></tr><!--EndFragment--></table><script>alert(1)</script></body></html>",
    );
    assert_eq!(pasted_tables_markdown(html).as_deref(), Some("| A   | 1   |\n| --- | --- |\n| B   | 2   |\n"));
}

/// Text copied together with the table is kept as text around it:
/// paragraphs apart, lines of one block together.
#[test]
fn text_around_a_table_is_kept() {
    let html = "<p>Hi Gleb,</p><div>line one</div><div>line two</div><table><tr><td>a</td><td>b</td></tr></table><p>Thanks<br>Anna</p>";
    assert_eq!(
        pasted_tables_markdown(html).as_deref(),
        Some("Hi Gleb,\n\nline one\nline two\n\n| a   | b   |\n| --- | --- |\n\nThanks\nAnna\n")
    );
}

/// One very long cell does not push every row of the source far to the right.
#[test]
fn padding_stops_at_a_limit() {
    let long = "x".repeat(60);
    let html = format!("<table><tr><td>a</td><td>b</td></tr><tr><td>{long}</td><td>2</td></tr></table>");
    let markdown = pasted_tables_markdown(&html).unwrap();
    let first = markdown.lines().next().unwrap();
    assert_eq!(first, format!("| a{} | b   |", " ".repeat(39)));
    assert!(markdown.contains(&format!("| {long} | 2   |")));
}

/// What paste writes is what is sent: the pasted Markdown renders as a real
/// table, and a `<br>` inside a cell is a line break there.
#[test]
fn the_pasted_markdown_renders_as_a_table() {
    let html = "<table><tr><td>Name</td><td>Notes</td></tr><tr><td>A</td><td>l1<br>l2</td></tr></table>";
    let markdown = pasted_tables_markdown(html).unwrap();
    let sent = markdown_to_email(&markdown).html;
    assert!(sent.contains("<table "), "{sent}");
    assert!(sent.contains("l1<br />\nl2</td>") || sent.contains("l1<br />l2</td>"), "{sent}");
    assert!(!sent.contains("&lt;br&gt;"), "{sent}");
}

/// Outside a table `<br>` typed as text stays text, like any raw HTML.
#[test]
fn a_typed_line_break_tag_outside_a_table_stays_text() {
    let sent = markdown_to_email("a<br>b\n").html;
    assert!(sent.contains("a&lt;br&gt;b"), "{sent}");
}
