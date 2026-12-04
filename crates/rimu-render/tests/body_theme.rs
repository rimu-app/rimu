//! Which documents get the themed body (`<body class="rimu-text">`).

mod common;

use common::allow;
use rimu_render::markdown_preview;

const THEMED: &str = "<body class=\"rimu-text\">";

#[test]
fn markdown_preview_body_is_themed() {
    assert!(markdown_preview("# hi").contains(THEMED));
}

#[test]
fn unstyled_html_body_is_themed() {
    assert!(allow("<p>plain</p>").document.contains(THEMED));
}

#[test]
fn light_only_html_body_is_bare() {
    let doc = allow("<p style=\"color:#111\">x</p>").document;
    assert!(!doc.contains("rimu-text\">"));
    assert!(doc.contains("<body>"));
}

#[test]
fn dark_declaring_html_body_is_bare() {
    let doc =
        allow("<html><head><meta name=\"color-scheme\" content=\"light dark\"></head><body><p>x</p></body></html>")
            .document;
    assert!(!doc.contains("rimu-text\">"));
    assert!(doc.contains("<body>"));
}
