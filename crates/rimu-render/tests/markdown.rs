//! Outgoing Markdown rendering.

use rimu_render::{markdown_preview, markdown_to_email, render_plain_text, CSP_BLOCK};

#[test]
fn commonmark_basics() {
    let out = markdown_to_email("# T\n\nsome *em* and **strong** and `code`\n\n- a\n- b\n");
    assert!(out.html.contains("<h1>T</h1>"));
    assert!(out.html.contains("<em>em</em>"));
    assert!(out.html.contains("<strong>strong</strong>"));
    assert!(out.html.contains("<code>code</code>"));
    assert!(out.html.contains("<li>a</li>"));
}

#[test]
fn extensions_tables_strike_tasks_footnotes() {
    let md = "|a|b|\n|-|-|\n|1|2|\n\n~~gone~~\n\n- [x] done\n- [ ] todo\n\nnote[^1]\n\n[^1]: the footnote\n";
    let html = markdown_to_email(md).html;
    assert!(html.contains("<table ") && html.contains(">a</th>") && html.contains(">2</td>"));
    assert!(html.contains("<del>gone</del>"));
    assert!(html.contains("type=\"checkbox\"") && html.contains("checked"));
    assert!(html.contains("footnote-reference") && html.contains("the footnote"));
}

/// A table carries its grid lines as inline styles (mail clients drop style
/// blocks): collapsed borders, a 1px light grey line and padding on every
/// cell, semibold left-aligned header cells.
#[test]
fn tables_have_inline_grid_lines() {
    let html = markdown_to_email("| a | b |\n| - | - |\n| 1 | 2 |\n").html;
    let cell = "border:1px solid #c8ccd1;padding:6px 10px";
    assert!(html.contains("<table style=\"border-collapse:collapse\">"), "{html}");
    assert!(html.contains(&format!("<th style=\"{cell};font-weight:600;text-align:left\">a</th>")), "{html}");
    assert!(html.contains(&format!("<td style=\"{cell}\">2</td>")), "{html}");
    assert_eq!(html.matches("<th style=").count(), 2);
    assert_eq!(html.matches("<td style=").count(), 2);
    assert!(!html.contains("<th>") && !html.contains("<td>") && !html.contains("<table>"));
    // The preview shows the same HTML.
    assert!(markdown_preview("| a |\n| - |\n| 1 |\n").contains(&format!("<td style=\"{cell}\">1</td>")));
}

/// A column's alignment from the separator row (`:--`, `:-:`, `--:`) wins
/// over the header's default left alignment and applies to its body cells.
#[test]
fn table_column_alignment_is_honoured() {
    let html = markdown_to_email("| l | c | r | n |\n| :- | :-: | -: | - |\n| 1 | 2 | 3 | 4 |\n").html;
    let cell = "border:1px solid #c8ccd1;padding:6px 10px";
    let head = format!("{cell};font-weight:600;text-align:left");
    assert!(html.contains(&format!("<th style=\"{head};text-align: left\">l</th>")), "{html}");
    assert!(html.contains(&format!("<th style=\"{head};text-align: center\">c</th>")), "{html}");
    assert!(html.contains(&format!("<th style=\"{head};text-align: right\">r</th>")), "{html}");
    assert!(html.contains(&format!("<th style=\"{head}\">n</th>")), "{html}");
    assert!(html.contains(&format!("<td style=\"{cell};text-align: center\">2</td>")), "{html}");
    assert!(html.contains(&format!("<td style=\"{cell};text-align: right\">3</td>")), "{html}");
    assert!(html.contains(&format!("<td style=\"{cell}\">4</td>")), "{html}");
}

/// Table markup typed as text or code stays text: only real tables are styled.
#[test]
fn typed_table_tags_are_not_styled() {
    let html = markdown_to_email("a <table> and <td> here\n\n`<th>`\n\n```\n<table><td>x</td></table>\n```\n").html;
    assert!(!html.contains("border"), "{html}");
    assert!(html.contains("&lt;table&gt;") && html.contains("&lt;th&gt;"));
}

#[test]
fn raw_html_is_escaped_not_passed_through() {
    let md = "hi <script>alert(1)</script> <b onclick=x>b</b>\n\n<div onclick=\"x\">block</div>\n\n<img src=x onerror=alert(1)>\n";
    let html = markdown_to_email(md).html;
    assert!(!html.contains("<script"));
    assert!(!html.contains("<div onclick"));
    assert!(!html.contains("<img"));
    assert!(!html.contains("<b onclick"));
    assert!(html.contains("&lt;script&gt;"));
}

#[test]
fn unsafe_link_and_image_schemes_are_blanked() {
    let html = markdown_to_email("[x](javascript:alert(1)) ![y](vbscript:z)").html;
    assert!(!html.to_ascii_lowercase().contains("script:"));
    let ok =
        markdown_to_email("[x](https://e.com) [m](mailto:a@b.c) ![c](cid:logo) ![d](data:image/png;base64,AA)").html;
    assert!(ok.contains("href=\"https://e.com\""));
    assert!(ok.contains("mailto:a@b.c"));
    assert!(ok.contains("src=\"cid:logo\""));
    assert!(ok.contains("src=\"data:image/png;base64,AA\""));
    assert!(!markdown_to_email("[x](data:text/html,hi)").html.contains("data:"));
}

#[test]
fn text_part_is_source_with_normalized_newlines() {
    let out = markdown_to_email("a\r\nb\rc\n![alt](cid:x@y)");
    assert_eq!(out.text, "a\nb\nc\n![alt](cid:x@y)");
}

#[test]
fn preview_is_a_block_csp_document() {
    let doc = markdown_preview("# Hi <script>x</script>");
    assert!(doc.starts_with("<!DOCTYPE html>"));
    assert!(doc.contains(CSP_BLOCK));
    assert!(doc.contains("img-src data: rimu-cid:"));
    assert!(doc.contains("<h1>Hi"));
    assert!(!doc.contains("<script>x"));
}

#[test]
fn plain_text_document() {
    let doc = render_plain_text("<b>x</b>\nhttps://e.com");
    assert!(doc.contains("&lt;b&gt;x&lt;/b&gt;"));
    assert!(doc.contains("white-space: pre-wrap"));
    assert!(doc.contains(CSP_BLOCK));
}

#[test]
fn a_single_line_break_is_a_line_break_in_the_mail() {
    use rimu_render::markdown_to_email;
    let body = markdown_to_email("Hi Anna,\nthanks for the invoice.\n\n-- \nGleb\nRimu");
    assert!(body.html.contains("Hi Anna,<br />\nthanks for the invoice."), "{}", body.html);
    assert!(
        body.html.contains("</p>\n<p>--<br />\nGleb<br />\nRimu</p>"),
        "a blank line still starts a paragraph, and the signature keeps its lines: {}",
        body.html
    );
    assert_eq!(body.text, "Hi Anna,\nthanks for the invoice.\n\n-- \nGleb\nRimu");

    let code = markdown_to_email("```\nline one\nline two\n```");
    assert!(code.html.contains("line one\nline two") && !code.html.contains("<br"), "{}", code.html);
    let list = markdown_to_email("- one\n- two");
    assert!(!list.html.contains("<br"), "list items are not broken: {}", list.html);
}
