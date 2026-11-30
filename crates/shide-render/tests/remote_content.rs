//! Remote-content detection and cid rewriting.

mod common;
use common::{allow, block};

#[test]
fn detects_remote_references() {
    let cases = [
        "<img src=\"https://t.example/p.gif\">",
        "<img src=\"http://t.example/p.gif\">",
        "<img src=\"//t.example/p.gif\">",
        "<img srcset=\"a.png 1x, https://t.example/b.png 2x\" src=\"cid:a\">",
        "<table background=\"https://t.example/bg.png\"><tr><td>x</td></tr></table>",
        "<table><tr><td background=\"http://t.example/bg.png\">x</td></tr></table>",
        "<div style=\"background:url(https://t.example/b.png)\">x</div>",
        "<div style=\"background: URL( 'http://t.example/b.png' )\">x</div>",
        "<style>p{background:url(\"https://t.example/b.png\")}</style><p>x</p>",
        "<style>@import url(https://t.example/a.css);</style><p>x</p>",
        "<style>@import 'https://t.example/a.css';</style><p>x</p>",
    ];
    for html in cases {
        assert!(block(html).has_remote_content, "block: {html}");
        assert!(allow(html).has_remote_content, "allow: {html}");
    }
}

#[test]
fn no_false_positives() {
    let cases = [
        "<img src=\"data:image/png;base64,AAAA\">",
        "<img src=\"cid:logo@mail\">",
        "<a href=\"https://example.com/\">link</a><p>see https://example.com</p>",
        "<div style=\"color:red;background:url(data:image/png;base64,AAAA)\">x</div>",
        "<style>p{color:red}</style><p>x</p>",
    ];
    for html in cases {
        assert!(!block(html).has_remote_content, "{html}");
    }
}

#[test]
fn cid_sources_are_rewritten() {
    let doc = block("<img src=\"cid:logo@mail.example\" alt=\"l\">").document;
    assert!(doc.contains("src=\"shide-cid:logo%40mail.example\""), "{doc}");
    assert!(!doc.contains("src=\"cid:"));
    let spaced = block("<img src=\"CID:a b\">").document;
    assert!(spaced.contains("shide-cid:a%20b"));
}

#[test]
fn cid_links_are_dropped() {
    let doc = block("<a href=\"cid:x\">x</a>").document;
    assert!(!doc.contains("cid:x"));
}

#[test]
fn remote_images_stay_in_markup_only_when_allowed() {
    // Blocked images are replaced by a placeholder; the CSP blocks whatever else is remote.
    let html = "<img src=\"https://t.example/p.gif\">";
    assert!(!block(html).document.contains("https://t.example/p.gif"));
    assert!(block(html).document.contains("p.gif · blocked from t.example"));
    assert!(allow(html).document.contains("https://t.example/p.gif"));
}

#[test]
fn csp_differs_by_policy() {
    let b = block("<p>x</p>").document;
    let a = allow("<p>x</p>").document;
    assert!(b.contains("content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid:\""));
    assert!(
        a.contains("content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data: shide-cid: https: http:\"")
    );
    for doc in [&a, &b] {
        assert!(doc.starts_with("<!DOCTYPE html>"));
        assert!(doc.contains("<meta charset=\"utf-8\">"));
        assert!(doc.contains("<style id=\"shide-base\">"));
        assert!(doc.find("Content-Security-Policy").unwrap() < doc.find("<body>").unwrap());
    }
}

#[test]
fn counts_images_and_removes_trackers() {
    let html = "<p>Hi</p>\
        <img src=\"https://cdn.example/a.png\" width=\"600\">\
        <img src=\"https://cdn.example/b.png\">\
        <img src=\"https://t.example/open?id=1&amp;u=2\" width=\"1\" height=\"1\">\
        <img src=\"http://t.example/p.gif\" style=\"display:none\">\
        <img src=\"https://t.example/q.gif\" height=\"0\" alt=\"a > b\">\
        <img src=\"cid:logo\" width=\"1\">";
    for rendered in [block(html), allow(html)] {
        assert_eq!((rendered.remote_images, rendered.trackers), (2, 3), "{}", rendered.document);
        assert!(rendered.has_remote_content);
        assert!(!rendered.document.contains("t.example"), "trackers are gone: {}", rendered.document);
        assert!(rendered.document.contains("shide-cid:logo"), "inline images stay");
    }
    let allowed = allow(html).document;
    assert!(allowed.contains("cdn.example/a.png") && allowed.contains("cdn.example/b.png"));
    assert!(!common::body_lower(&allowed).contains("shide-blocked"));
}

#[test]
fn blocked_images_become_placeholders() {
    let html = "<p>Chart:</p>\
        <img src=\"https://cdn.ruiz.dev/img/roadmap-q1.png?v=2\" width=\"520\" height=\"180\">\
        <img src=\"https://cdn.ruiz.dev/\" alt=\"A <b> chart\">\
        <img src=\"https://cdn.ruiz.dev/x/\" width=\"100%\">";
    let body = common::body_lower(&block(html).document);
    assert!(!body.contains("<img"), "no remote image is left: {body}");
    assert!(body.contains("<div class=\"shide-blocked\" style=\"width:520px;height:180px\"><div><svg"));
    assert!(body.contains("<span>roadmap-q1.png · blocked from cdn.ruiz.dev</span>"), "{body}");
    assert!(body.contains("<span>a &lt;b&gt; chart · blocked from cdn.ruiz.dev</span>"), "{body}");
    assert!(
        body.contains("<div class=\"shide-blocked\" style=\"min-width:48px\"><div><svg"),
        "no size without both dimensions: {body}"
    );
    assert!(body.contains("<span>image · blocked from cdn.ruiz.dev</span>"), "{body}");
}

#[test]
fn small_blocked_images_drop_the_caption_then_the_icon() {
    let logo =
        common::body_lower(&block("<img src=\"https://x.example/logo.png\" width=\"74\" height=\"24\">").document);
    assert!(logo.contains("style=\"width:74px;height:24px\"><div><svg") && !logo.contains("blocked from"), "{logo}");
    let dot = common::body_lower(&block("<img src=\"https://x.example/a.png\" width=\"20\" height=\"20\">").document);
    assert!(dot.contains("<div class=\"shide-blocked\" style=\"width:20px;height:20px\"><div></div></div>"), "{dot}");
}

#[test]
fn a_message_with_only_trackers_has_nothing_to_load() {
    let rendered = block("<p>Hi</p><img src=\"https://t.example/p.gif\" width=\"1\" height=\"1\">");
    assert_eq!((rendered.remote_images, rendered.trackers), (0, 1));
    assert!(!rendered.has_remote_content);
}

#[test]
fn remote_css_counts_as_content_but_not_as_an_image() {
    let rendered = block("<div style=\"background:url(https://cdn.example/bg.png)\">x</div>");
    assert_eq!((rendered.remote_images, rendered.trackers), (0, 0));
    assert!(rendered.has_remote_content);
}
