//! Translating a rendered mail: the text changes, the safety rules do not.

mod common;

use common::body_lower;
use rimu_render::{render_html_translated, ContentPolicy, Layout, Quotes, RemoteContent, RenderedHtml, TrackerList};

/// A translator that upper-cases the text of each fragment and keeps its
/// tags and character references.
fn shout(fragments: &[&str]) -> Vec<String> {
    fragments
        .iter()
        .map(|fragment| {
            let mut out = String::new();
            let mut rest = *fragment;
            while let Some(at) = rest.find(['<', '&']) {
                out.push_str(&rest[..at].to_uppercase());
                let close = if rest[at..].starts_with('<') { '>' } else { ';' };
                let end = rest[at..].find(close).map_or(rest.len(), |i| at + i + 1);
                out.push_str(&rest[at..end]);
                rest = &rest[end..];
            }
            out.push_str(&rest.to_uppercase());
            out
        })
        .collect()
}

/// Renders `html` translated by `translate`, remote content blocked.
fn translated(html: &str, quotes: Quotes, translate: &dyn Fn(&[&str]) -> Vec<String>) -> RenderedHtml {
    render_html_translated(
        html,
        &ContentPolicy {
            remote_content: RemoteContent::Block,
            trackers: &TrackerList::bundled(),
            quotes,
            layout: Layout::AsSent,
        },
        None,
        Some(translate),
    )
}

#[test]
fn text_is_translated_and_markup_links_and_styles_are_kept() {
    let html =
        "<style>.x{color:red}</style><p class=\"x\">Hello <a href=\"https://shop.example/a?b=1\">dear friend</a></p>";
    let doc = translated(html, Quotes::Keep, &shout).document;
    assert!(doc.contains(".x{color:red}"));
    assert!(doc.contains("<p class=\"x\">HELLO <a href=\"https://shop.example/a?b=1\""));
    assert!(doc.contains(">DEAR FRIEND</a></p>"));
}

#[test]
fn a_translator_cannot_bring_markup_into_the_document() {
    let hostile = |fragments: &[&str]| {
        fragments.iter().map(|_| "<img src=\"https://t.example/p.gif\"><script>x()</script>hi".to_string()).collect()
    };
    let rendered = translated("<p>Hello</p>", Quotes::Keep, &hostile);
    let body = body_lower(&rendered.document);
    assert!(body.contains("<p>hello</p>"));
    assert!(!body.contains("<script") && !body.contains("t.example"));
}

#[test]
fn remote_images_stay_blocked_and_counted_in_a_translated_mail() {
    let html = "<p>Hello</p><img src=\"https://cdn.example/hero.jpg\" width=\"600\" height=\"200\">";
    let rendered = translated(html, Quotes::Keep, &shout);
    assert!(rendered.has_remote_content);
    assert_eq!(rendered.remote_images, 1);
    assert!(rendered.document.contains("HELLO"));
    assert!(!rendered.document.contains("src=\"https://cdn.example/hero.jpg\""));
}

#[test]
fn quoted_messages_are_folded_in_a_translated_mail() {
    let html = "<div>Thanks, see you there.</div>\
        <div class=\"gmail_quote\"><div class=\"gmail_attr\">On Mon, Anna wrote:</div>\
        <blockquote class=\"gmail_quote\">Shall we meet at noon?</blockquote></div>";
    let doc = translated(html, Quotes::Fold { is_forward: false }, &shout).document;
    let reply = doc.find("THANKS, SEE YOU THERE.").expect("translated reply");
    let fold = doc.find("<details class=\"rimu-quote\" data-rimu-level=\"1\"").expect("folded quote");
    let quoted = doc.find("SHALL WE MEET AT NOON?").expect("translated quote");
    assert!(reply < fold && fold < quoted);
}
