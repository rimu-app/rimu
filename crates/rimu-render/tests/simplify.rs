//! Simplified mail: the sender's text, links, lists and pictures in the
//! reader's own font and colours, without the sender's layout.
//!
//! What must hold: hidden text (preheaders) is gone, styles and layout
//! tables are gone, real data tables stay tables, and everything the other
//! passes do (remote content, trackers, translation, search marks, quote
//! folding) works on a simplified body as on one shown as sent.

mod common;

use common::body_lower;
use rimu_render::{
    render_html, render_html_translated, ColorSupport, ContentPolicy, Layout, Quotes, RemoteContent, RenderedHtml,
    TrackerList, BASE_STYLE, QUOTE_OPEN_PREFIX,
};

const NEWSLETTER: &str = include_str!("fixtures/simplify/newsletter.html");
const RECEIPT: &str = include_str!("fixtures/simplify/receipt.html");
const GMAIL: &str = include_str!("fixtures/quotes/gmail.html");
const OUTLOOK_WINDOWS: &str = include_str!("fixtures/quotes/outlook_windows.html");
const APPLE_MAIL: &str = include_str!("fixtures/quotes/apple_mail.html");
const THUNDERBIRD: &str = include_str!("fixtures/quotes/thunderbird.html");

/// Renders `html` in a layout under a remote-content policy, quotes kept.
fn render(html: &str, layout: Layout, remote_content: RemoteContent) -> RenderedHtml {
    render_html(
        html,
        &ContentPolicy { remote_content, trackers: &TrackerList::bundled(), quotes: Quotes::Keep, layout },
    )
}

/// The lower-case `<body>` part of `html` rendered simplified, remote content blocked.
fn simple(html: &str) -> String {
    body_lower(&render(html, Layout::Simplified, RemoteContent::Block).document)
}

#[test]
fn as_sent_is_what_it_was() {
    let html =
        "<table width=\"600\" bgcolor=\"#fff\"><tr><td style=\"color:red\" align=\"center\">Hi</td></tr></table>";
    let doc = render(html, Layout::AsSent, RemoteContent::Block).document;
    assert!(doc.contains("<td style=\"color:red\" align=\"center\">Hi</td>"), "{doc}");
    assert!(doc.contains("<body>"));
}

#[test]
fn hidden_text_is_removed_before_styles_are_dropped() {
    for hidden in [
        "<div style=\"display:none\">Preheader text</div>",
        "<div style=\"DISPLAY: None !important;\">Preheader text</div>",
        "<span style=\"visibility:hidden\">Preheader text</span>",
        "<div style=\"max-height:0;overflow:hidden\">Preheader text</div>",
        "<div style=\"height:0px; overflow: hidden;\">Preheader text</div>",
        "<span style=\"font-size:0;line-height:0\">Preheader text</span>",
        "<span style=\"font-size:0px\">Preheader text</span>",
        "<div style=\"opacity:0\">Preheader text</div>",
        "<div style=\"mso-hide:all\">Preheader text</div>",
        "<style>.pre{display:none!important}</style><div class=\"pre\">Preheader text</div>",
        "<style>#pre, .other { visibility: hidden }</style><div id=\"pre\">Preheader text</div>",
    ] {
        let body = simple(&format!("{hidden}<p>Shown text</p>"));
        assert!(!body.contains("preheader"), "{hidden} gave {body}");
        assert!(body.contains("<p>shown text</p>"), "{hidden} gave {body}");
    }
}

#[test]
fn what_is_not_hidden_stays() {
    for shown in [
        // A wrapper that only removes the gaps between its children.
        "<div style=\"font-size:0\"><span style=\"font-size:14px\">Kept text</span></div>",
        "<div style=\"font-size:0\"><font size=\"3\">Kept text</font></div>",
        // No overflow: the text spills out and is seen.
        "<div style=\"height:0\">Kept text</div>",
        // Hidden only on small screens.
        "<style>@media (max-width:600px){.wide{display:none}}</style><div class=\"wide\">Kept text</div>",
        // The element's own style shows it again.
        "<style>.m{display:none}</style><div class=\"m\" style=\"display:block\">Kept text</div>",
        "<div style=\"opacity:0.8\">Kept text</div>",
    ] {
        let body = simple(shown);
        assert!(body.contains("kept text"), "{shown} gave {body}");
    }
}

#[test]
fn styles_and_presentation_attributes_are_dropped() {
    let html = "<style>p{color:red}</style>\
        <div style=\"background:#000;color:#fff\" bgcolor=\"#000000\" align=\"center\" class=\"box\" id=\"top\">\
        <p style=\"font-family:Georgia\" dir=\"rtl\" lang=\"he\">Text <font color=\"red\" face=\"Arial\" size=\"2\">red</font> \
        <center>middle</center></p></div>";
    let body = simple(html);
    for gone in ["<style", "style=", "bgcolor", "align=", "color", "face=", "size=", "<font", "<center", "georgia"] {
        assert!(!body.contains(gone), "{gone} in {body}");
    }
    assert!(body.contains("<div class=\"box\" id=\"top\">"), "{body}");
    assert!(body.contains("<p dir=\"rtl\" lang=\"he\">text red"), "{body}");
    assert!(body.contains("middle"));
}

#[test]
fn headings_lists_links_quotes_and_code_are_kept() {
    let html = "<h1 style=\"font-size:40px\">Title</h1><ul><li>One</li><li>Two</li></ul><ol start=\"3\"><li>Three</li></ol>\
        <p><a href=\"https://example.com/a?b=1&amp;c=2\" style=\"background:#00f;padding:12px 24px;color:#fff\">Open it</a></p>\
        <blockquote type=\"cite\">Quoted</blockquote><pre>let x = 1;</pre><p><b>bold</b> <em>em</em><br>line</p><hr>";
    let body = simple(html);
    for kept in [
        "<h1>title</h1>",
        "<ul><li>one</li><li>two</li></ul>",
        "<ol start=\"3\"><li>three</li></ol>",
        "<a href=\"https://example.com/a?b=1&amp;c=2\" rel=\"noopener noreferrer\">open it</a>",
        "<blockquote type=\"cite\">quoted</blockquote>",
        "<pre>let x = 1;</pre>",
        "<b>bold</b> <em>em</em><br>line",
        "<hr>",
    ] {
        assert!(body.contains(kept), "{kept} not in {body}");
    }
}

#[test]
fn layout_tables_become_blocks_in_reading_order() {
    let html = "<table width=\"100%\" cellpadding=\"0\" cellspacing=\"0\" border=\"0\"><tr><td align=\"center\">\
        <table width=\"600\"><tbody><tr><td class=\"head\">Brand</td></tr>\
        <tr><td><table><tr><td width=\"300\">Left column</td><td width=\"300\">Right column</td></tr></table></td></tr>\
        <tr><td height=\"20\">&nbsp;</td></tr>\
        <tr><td>Footer text</td></tr></tbody></table></td></tr></table>";
    let body = simple(html);
    for gone in ["<table", "<tr", "<td", "<tbody", "width", "&nbsp;"] {
        assert!(!body.contains(gone), "{gone} in {body}");
    }
    let order: Vec<usize> = ["brand", "left column", "right column", "footer text"]
        .iter()
        .map(|text| body.find(text).unwrap_or_else(|| panic!("{text} not in {body}")))
        .collect();
    assert!(order.windows(2).all(|pair| pair[0] < pair[1]), "{order:?} in {body}");
    // Each cell is a block of its own, and keeps its class.
    assert!(body.contains("<div class=\"head rimu-cell\">brand</div>"), "{body}");
    assert!(body.contains("<div class=\"rimu-cell\">left column</div><div class=\"rimu-cell\">right column</div>"));
}

#[test]
fn data_tables_stay_tables() {
    // Header cells.
    let with_headers = "<table style=\"width:100%\" cellpadding=\"4\"><thead><tr><th align=\"left\">Item</th><th>Price</th></tr></thead>\
        <tbody><tr><td width=\"70%\">Coffee beans</td><td bgcolor=\"#eee\">$14.00</td></tr></tbody></table>";
    let body = simple(with_headers);
    assert!(
        body.contains(
            "<table><thead><tr><th>item</th><th>price</th></tr></thead><tbody><tr><td>coffee beans</td><td>$14.00</td></tr></tbody></table>"
        ),
        "{body}"
    );
    // A border.
    let bordered = "<table border=\"1\"><tr><td>Only cell with a long explanation of something</td></tr></table>";
    assert!(simple(bordered).contains("<table><tbody><tr><td>only cell"), "{}", simple(bordered));
    // Several rows of the same number of short cells.
    let rows = "<table><tr><td>Subtotal</td><td>$20.00</td></tr><tr><td>Shipping</td><td>$4.00</td></tr>\
        <tr><td colspan=\"2\">Thank you</td></tr></table>";
    let body = simple(rows);
    assert!(body.contains("<tr><td>subtotal</td><td>$20.00</td></tr>"), "{body}");
    assert!(body.contains("<td colspan=\"2\">thank you</td>"), "{body}");
}

#[test]
fn tables_that_only_look_like_data_are_layout() {
    for layout in [
        // One row of columns.
        "<table><tr><td>Left</td><td>Right</td></tr></table>",
        // Rows of different shapes.
        "<table><tr><td>A</td><td>B</td></tr><tr><td>C</td><td>D</td><td>E</td></tr></table>",
        // Long text in the cells.
        &format!("<table><tr><td>{0}</td><td>x</td></tr><tr><td>{0}</td><td>y</td></tr></table>", "word ".repeat(60)),
        // Spacer columns around one column of text.
        "<table><tr><td>&nbsp;</td><td>First</td></tr><tr><td>&nbsp;</td><td>Second</td></tr></table>",
        // Header cells used as columns that hold whole sections.
        "<table><tr><th><table><tr><td>Section</td></tr></table></th><th><h2>Other</h2></th></tr></table>",
        // "No border".
        "<table border=\"0\"><tr><td>Just text</td></tr></table>",
    ] {
        let body = simple(layout);
        assert!(!body.contains("<table") && !body.contains("<td") && !body.contains("<th"), "{layout} gave {body}");
    }
}

#[test]
fn a_data_table_inside_a_layout_table_is_kept() {
    let body = simple(RECEIPT);
    assert_eq!(body.matches("<table").count(), 1, "{body}");
    assert!(body.contains("<th>item</th><th>qty</th><th>price</th>"), "{body}");
    assert!(body.contains("<td>ethiopia guji, 340 g</td><td>2</td><td>$36.00</td>"), "{body}");
    assert!(body.contains("order #48213"));
    assert!(!body.contains("style=") && !body.contains("bgcolor"));
}

#[test]
fn spacer_images_go_and_real_images_keep_their_size() {
    let html = "<p><img src=\"cid:spacer\" width=\"1\" height=\"20\"><img src=\"cid:gap\" height=\"2\" width=\"600\">\
        <img src=\"data:image/gif;base64,R0lGOD\" style=\"width:1px;height:1px\">\
        <img src=\"cid:photo\" width=\"1200\" height=\"800\" style=\"display:block;width:100%\" align=\"left\" border=\"0\" alt=\"A photo\"></p>";
    let body = simple(html);
    assert_eq!(body.matches("<img").count(), 1, "{body}");
    assert!(body.contains("<img src=\"rimu-cid:photo\" width=\"1200\" height=\"800\" alt=\"a photo\">"), "{body}");
    assert!(BASE_STYLE.contains("img{max-width:100%;height:auto}"));
}

#[test]
fn blocked_image_placeholders_survive_and_a_forged_one_does_not() {
    let html = "<p><img src=\"https://cdn.example.com/hero.png\" width=\"600\" height=\"200\"></p>\
        <div class=\"rimu-blocked\" style=\"position:fixed;width:9999px\">forged</div>";
    let body = simple(html);
    assert!(body.contains("<div class=\"rimu-blocked\" style=\"width:600px;height:200px\"><div><svg"), "{body}");
    assert!(body.contains("hero.png · blocked from cdn.example.com"));
    assert!(body.contains("<div class=\"rimu-blocked\">forged</div>"), "{body}");
    assert!(!body.contains("position:fixed"));
}

#[test]
fn empty_blocks_and_runs_of_line_breaks_are_tidied() {
    let html = "<div><div>&nbsp;</div><p> </p><span>\u{200c}&nbsp;\u{200c}</span><div><br></div>\
        <p>One<br><br><br><br>Two</p><a href=\"https://example.com/\"></a></div>";
    let body = simple(html);
    assert_eq!(
        body.trim().trim_end_matches("</html>").trim().trim_end_matches("</body>").trim(),
        "<div><p>one<br><br>two</p></div>"
    );
}

#[test]
fn large_and_bold_text_keeps_its_emphasis() {
    let html = "<table><tr><td style=\"font-size:28px;font-weight:bold\">Your weekly digest</td></tr>\
        <tr><td style=\"font-size:14px\"><span style=\"font-weight:700\">Total</span> and <font size=\"6\">Big</font></td></tr></table>";
    let body = simple(html);
    assert!(body.contains("<div class=\"rimu-cell rimu-h rimu-b\">your weekly digest</div>"), "{body}");
    assert!(body.contains("<span class=\"rimu-b\">total</span> and <span class=\"rimu-h\">big</span>"), "{body}");
    // A button is a plain link: its own size and weight are dropped.
    let button = simple("<a href=\"https://x.example/\" style=\"font-size:22px;font-weight:bold\">Open</a>");
    assert!(button.contains("<a href=\"https://x.example/\""), "{button}");
    assert!(!button.contains("rimu-b") && !button.contains("rimu-h"), "{button}");
    // A whole mail in one large or bold box is not a heading.
    let long = format!("<div style=\"font-size:24px;font-weight:bold\">{}</div>", "word ".repeat(80));
    assert!(simple(&long).contains("<div>word"), "{}", simple(&long));
}

#[test]
fn simplified_mail_is_themed_and_needs_no_darkening() {
    let html = "<table bgcolor=\"#ffffff\"><tr><td style=\"color:#333333\"><font color=\"#000\">Hello</font></td></tr></table>";
    let as_sent = render(html, Layout::AsSent, RemoteContent::Block);
    assert_eq!(as_sent.color_support, ColorSupport::LightOnly);
    let simplified = render(html, Layout::Simplified, RemoteContent::Block);
    assert_eq!(simplified.color_support, ColorSupport::Unstyled);
    assert!(simplified.document.contains("<body class=\"rimu-text rimu-simple\">"), "{}", simplified.document);
    // Mail that declares dark support is themed like any other once simplified.
    let dark = "<meta name=\"color-scheme\" content=\"light dark\"><p style=\"color:#111\">x</p>";
    assert_eq!(render(dark, Layout::Simplified, RemoteContent::Block).color_support, ColorSupport::Unstyled);
}

#[test]
fn the_simplified_style_reads_the_theme_and_keeps_lines_readable() {
    for needle in [
        ".rimu-simple{margin:4px 0;max-width:640px;line-height:1.4667}",
        ".rimu-simple a{color:var(--rimu-text-accent,",
        ".rimu-simple td,.rimu-simple th{",
        ".rimu-simple pre{white-space:pre-wrap}",
    ] {
        assert!(BASE_STYLE.contains(needle), "{needle}");
    }
}

#[test]
fn remote_content_and_trackers_are_reported_as_for_mail_as_sent() {
    for policy in [RemoteContent::Block, RemoteContent::Allow] {
        let as_sent = render(NEWSLETTER, Layout::AsSent, policy);
        let simplified = render(NEWSLETTER, Layout::Simplified, policy);
        assert!(as_sent.has_remote_content && as_sent.remote_images >= 2 && as_sent.trackers >= 2, "{as_sent:?}");
        assert_eq!(simplified.has_remote_content, as_sent.has_remote_content);
        assert_eq!(simplified.remote_images, as_sent.remote_images);
        assert_eq!(simplified.trackers, as_sent.trackers);
        assert_eq!(simplified.tracker_names, as_sent.tracker_names);
        assert_eq!(simplified.blocked_trackers, as_sent.blocked_trackers);
    }
    let blocked = body_lower(&render(NEWSLETTER, Layout::Simplified, RemoteContent::Block).document);
    assert!(!blocked.contains("<img"), "{blocked}");
    assert!(blocked.contains("class=\"rimu-blocked\""));
    let allowed = body_lower(&render(NEWSLETTER, Layout::Simplified, RemoteContent::Allow).document);
    assert!(allowed.contains("<img src=\"https://cdn.fieldnotes.example/hero.jpg\""), "{allowed}");
    assert!(!allowed.contains("list-manage.com") && !allowed.contains("open.gif"), "{allowed}");
    // A remote background named only in a dropped style still counts as remote content.
    let css_only = "<div style=\"background:url(https://cdn.example.com/bg.png)\">Text</div>";
    assert!(render(css_only, Layout::Simplified, RemoteContent::Block).has_remote_content);
}

#[test]
fn a_newsletter_reads_top_to_bottom_without_its_layout() {
    let body = simple(NEWSLETTER);
    for gone in [
        "<table",
        "<td",
        "style=\"p",
        "font-family",
        "<style",
        "bgcolor",
        "view this email in your browser",
        "<font",
        "<center",
    ] {
        assert!(!body.contains(gone), "{gone} in {body}");
    }
    let order: Vec<usize> = [
        "field notes",
        "the long way round",
        "three routes we walked this month",
        "read the full story",
        "coast path",
        "you receive this letter",
        "unsubscribe",
    ]
    .iter()
    .map(|text| body.find(text).unwrap_or_else(|| panic!("{text} not in {body}")))
    .collect();
    assert!(order.windows(2).all(|pair| pair[0] < pair[1]), "{order:?} in {body}");
    assert!(body.contains("<a href=\"https://fieldnotes.example/stories/long-way-round\" rel=\"noopener noreferrer\">read the full story</a>"));
    assert!(body.contains("<li>coast path, 14 km</li>"), "{body}");
}

#[test]
fn translation_and_search_marks_work_on_simplified_mail() {
    let shout = |fragments: &[&str]| -> Vec<String> {
        fragments
            .iter()
            .map(|fragment| {
                let mut out = String::new();
                let mut in_tag = false;
                for c in fragment.chars() {
                    in_tag = (in_tag || c == '<') && c != '>' || c == '<';
                    if in_tag || c == '>' {
                        out.push(c);
                    } else {
                        out.extend(c.to_uppercase());
                    }
                }
                out
            })
            .collect()
    };
    let find = |text: &str| text.match_indices("ROUTES").map(|(i, m)| i..i + m.len()).collect::<Vec<_>>();
    let policy = ContentPolicy {
        remote_content: RemoteContent::Block,
        trackers: &TrackerList::bundled(),
        quotes: Quotes::Keep,
        layout: Layout::Simplified,
    };
    let rendered = render_html_translated(NEWSLETTER, &policy, Some(&find), Some(&shout));
    let document = rendered.document;
    assert!(document.contains("THREE <mark class=\"rimu-match\">ROUTES</mark> WE WALKED THIS MONTH"), "{document}");
    assert!(document.contains(">READ THE FULL STORY</a>"));
    assert!(!document.contains("VIEW THIS EMAIL"), "hidden text must not be translated back in");
    assert!(!document.contains("<table"));
}

#[test]
fn quoted_messages_fold_in_simplified_mail_as_in_mail_as_sent() {
    for (name, html) in
        [("gmail", GMAIL), ("outlook", OUTLOOK_WINDOWS), ("apple", APPLE_MAIL), ("thunderbird", THUNDERBIRD)]
    {
        let folds = |layout: Layout| {
            let policy = ContentPolicy {
                remote_content: RemoteContent::Block,
                trackers: &TrackerList::bundled(),
                quotes: Quotes::Fold { is_forward: false },
                layout,
            };
            render_html(html, &policy).document.matches(QUOTE_OPEN_PREFIX).count()
        };
        let as_sent = folds(Layout::AsSent);
        assert!(as_sent >= 1, "{name}");
        assert_eq!(folds(Layout::Simplified), as_sent, "{name}");
    }
}

#[test]
fn hostile_nesting_and_broken_markup_do_not_break_the_pass() {
    let deep = format!("{}text{}", "<div>".repeat(5000), "</div>".repeat(5000));
    assert!(simple(&deep).contains("text"));
    let deep_tables = format!("{}cell{}", "<table><tr><td>".repeat(600), "</td></tr></table>".repeat(600));
    assert!(simple(&deep_tables).contains("cell"));
    for broken in
        ["<table><tr><td>open", "<p style=\"display:none\">gone<div>x", "<style>.a{display:none", "</div></p>text"]
    {
        let _ = simple(broken);
    }
    assert!(simple("<script>alert(1)</script><p onclick=\"x()\">safe</p>").contains("<p>safe</p>"));
}
