//! Shared helpers for integration tests.
#![allow(dead_code)]

use rimu_render::{render_html, ContentPolicy, Layout, Quotes, RemoteContent, RenderedHtml, TrackerList};

/// Renders `html` under the Block policy.
pub fn block(html: &str) -> RenderedHtml {
    render_html(
        html,
        &ContentPolicy {
            remote_content: RemoteContent::Block,
            trackers: &TrackerList::bundled(),
            quotes: Quotes::Keep,
            layout: Layout::AsSent,
        },
    )
}

/// Renders `html` under the Allow policy.
pub fn allow(html: &str) -> RenderedHtml {
    render_html(
        html,
        &ContentPolicy {
            remote_content: RemoteContent::Allow,
            trackers: &TrackerList::bundled(),
            quotes: Quotes::Keep,
            layout: Layout::AsSent,
        },
    )
}

/// Returns only the `<body>` part of a rendered document, lowercased.
pub fn body_lower(doc: &str) -> String {
    let tag = doc.find("<body").expect("body");
    let start = tag + doc[tag..].find('>').expect("body tag end") + 1;
    doc[start..].to_ascii_lowercase()
}

/// Returns the lowercased body with the raw text of every `<style>` element
/// removed, modelling how a browser re-parses it (raw text ends at the first
/// `</style`). Markup that escapes a style element stays visible.
pub fn body_outside_style_text(doc: &str) -> String {
    let mut rest = body_lower(doc);
    let mut out = String::new();
    while let Some(start) = rest.find("<style") {
        let open_end = rest[start..].find('>').map_or(rest.len(), |i| start + i + 1);
        out.push_str(&rest[..open_end]);
        let close = rest[open_end..].find("</style").map_or(rest.len(), |i| open_end + i);
        rest = rest[close..].to_string();
    }
    out.push_str(&rest);
    out
}
