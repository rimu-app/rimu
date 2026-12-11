//! HTML made safe to send on (the original of a forward).

use rimu_render::{
    markdown_to_email, render_html, sanitize_for_sending, ColorSupport, ContentPolicy, Layout, Quotes, RemoteContent,
    TrackerList,
};

#[test]
fn sending_keeps_the_markup_and_drops_what_display_drops() {
    let html = "<html><head><title>T</title><style>p{color:#333}</style></head><body>\
                <script>alert(1)</script>\
                <table bgcolor=\"#ffffff\"><tr><td style=\"padding:8px\"><p onclick=\"x()\">Hello <b>there</b></p></td></tr></table>\
                <a href=\"javascript:alert(1)\">bad</a> <a href=\"https://example.com/a\">good</a>\
                <form action=\"https://x.example\"><input name=\"q\"></form></body></html>";
    let sent = sanitize_for_sending(html, &TrackerList::bundled());
    assert!(sent.html.contains("<style>p{color:#333}</style>"), "{}", sent.html);
    assert!(sent.html.contains("<table bgcolor=\"#ffffff\">"), "{}", sent.html);
    assert!(sent.html.contains("<td style=\"padding:8px\"><p>Hello <b>there</b></p></td>"), "{}", sent.html);
    assert!(sent.html.contains("href=\"https://example.com/a\""));
    for gone in ["script", "alert", "onclick", "javascript", "<form", "<input", "<title", "<html", "<body"] {
        assert!(!sent.html.contains(gone), "{gone}: {}", sent.html);
    }
    assert!(sent.content_ids.is_empty());
}

#[test]
fn sending_keeps_cid_images_as_cid_and_lists_them() {
    let html = "<p><img src=\"CID:logo@mail.example\" alt=\"Logo\"><img src=\"cid:chart%201\">\
                <img src=\"cid:logo@mail.example\"></p><table><tr><td background=\"cid:bg\">x</td></tr></table>";
    let sent = sanitize_for_sending(html, &TrackerList::bundled());
    assert!(sent.html.contains("src=\"cid:logo%40mail.example\""), "{}", sent.html);
    assert!(sent.html.contains("src=\"cid:chart%201\""), "{}", sent.html);
    assert!(sent.html.contains("background=\"cid:bg\""), "{}", sent.html);
    assert!(!sent.html.contains("rimu-cid"));
    assert_eq!(sent.content_ids, ["logo@mail.example", "chart 1", "bg"]);
}

#[test]
fn sending_removes_trackers_and_leaves_other_remote_images_alone() {
    let html = "<p>News</p><img src=\"https://cdn.example/banner.png\" width=\"600\" height=\"200\">\
                <img src=\"https://stats.example/open.gif\" width=\"1\" height=\"1\">\
                <img src=\"https://x.list-manage.com/track/open.php?u=1\">";
    let sent = sanitize_for_sending(html, &TrackerList::bundled());
    assert!(
        sent.html.contains("<img src=\"https://cdn.example/banner.png\" width=\"600\" height=\"200\">"),
        "{}",
        sent.html
    );
    assert!(!sent.html.contains("stats.example") && !sent.html.contains("list-manage"), "{}", sent.html);
    assert!(!sent.html.contains("rimu-blocked"), "{}", sent.html);
}

#[test]
fn sent_html_displays_like_the_original_when_rendered_again() {
    let html = "<div style=\"color:#111\"><img src=\"cid:a@b\"><p>Body</p></div>";
    let trackers = TrackerList::bundled();
    let policy = ContentPolicy {
        remote_content: RemoteContent::Block,
        trackers: &trackers,
        quotes: Quotes::Keep,
        layout: Layout::AsSent,
    };
    let sent = sanitize_for_sending(html, &trackers);
    let again = render_html(&sent.html, &policy).document;
    assert!(again.contains("src=\"rimu-cid:a%40b\""), "{again}");
    assert_eq!(again, render_html(html, &policy).document);
}

/// A sent Markdown table keeps its grid lines when the message is read
/// again (in Sent), and the lines do not make the mail count as setting
/// colours of its own, so its text still follows the light or dark theme.
#[test]
fn a_sent_table_keeps_its_grid_lines_when_read_again() {
    let sent = markdown_to_email("| a | b |\n| :-: | - |\n| 1 | 2 |\n").html;
    let trackers = TrackerList::bundled();
    let policy = ContentPolicy {
        remote_content: RemoteContent::Block,
        trackers: &trackers,
        quotes: Quotes::Keep,
        layout: Layout::AsSent,
    };
    let read = render_html(&sent, &policy);
    assert!(read.document.contains("<table style=\"border-collapse:collapse\">"), "{}", read.document);
    assert!(read.document.contains("border:1px solid #c8ccd1;padding:6px 10px\">2</td>"), "{}", read.document);
    assert!(read.document.contains("font-weight:600;text-align:left;text-align: center\">a</th>"), "{}", read.document);
    assert_eq!(read.color_support, ColorSupport::Unstyled);
    assert!(!read.has_remote_content);
}
