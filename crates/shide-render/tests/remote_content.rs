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
fn remote_images_are_kept_in_markup_for_both_policies() {
    // The CSP, not the sanitizer, decides whether they load.
    let html = "<img src=\"https://t.example/p.gif\">";
    assert!(block(html).document.contains("https://t.example/p.gif"));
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
