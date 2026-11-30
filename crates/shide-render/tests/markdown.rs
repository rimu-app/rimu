//! Outgoing Markdown rendering.

use shide_render::{markdown_preview, markdown_to_email, render_plain_text, CSP_BLOCK};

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
    assert!(html.contains("<table>") && html.contains("<th>a</th>") && html.contains("<td>2</td>"));
    assert!(html.contains("<del>gone</del>"));
    assert!(html.contains("type=\"checkbox\"") && html.contains("checked"));
    assert!(html.contains("footnote-reference") && html.contains("the footnote"));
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
    assert!(doc.contains("img-src data: shide-cid:"));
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
    use shide_render::markdown_to_email;
    let body = markdown_to_email("Hi Anna,\nthanks for the invoice.\n\n-- \nGleb\nShide");
    assert!(body.html.contains("Hi Anna,<br />\nthanks for the invoice."), "{}", body.html);
    assert!(
        body.html.contains("</p>\n<p>--<br />\nGleb<br />\nShide</p>"),
        "a blank line still starts a paragraph, and the signature keeps its lines: {}",
        body.html
    );
    assert_eq!(body.text, "Hi Anna,\nthanks for the invoice.\n\n-- \nGleb\nShide");

    let code = markdown_to_email("```\nline one\nline two\n```");
    assert!(code.html.contains("line one\nline two") && !code.html.contains("<br"), "{}", code.html);
    let list = markdown_to_email("- one\n- two");
    assert!(!list.html.contains("<br"), "list items are not broken: {}", list.html);
}
