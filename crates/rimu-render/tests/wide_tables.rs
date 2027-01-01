//! Mail with fixed-width tables keeps the widths the app's reading pane fits
//! to, and the base style does not let table columns cut words.
//!
//! The fixtures are also loaded by the macOS app's `BodyFitWebTests`, which
//! lays them out in a real web view.

mod common;
use common::block;
use rimu_render::BASE_STYLE;

/// A 600px centred column holding a 430px table of seven narrow columns.
const RATINGS_TABLE: &str = include_str!("fixtures/ratings_table.html");

/// One 1100px table, wider than any reading pane.
const WIDE_TABLE: &str = include_str!("fixtures/wide_table.html");

#[test]
fn base_style_does_not_break_words_anywhere() {
    assert!(BASE_STYLE.contains("margin:16px 20px;overflow-wrap:break-word}"));
    for rule in BASE_STYLE.split('}').filter(|rule| rule.contains("overflow-wrap:anywhere")) {
        assert!(rule.starts_with("pre{"), "{rule}");
    }
}

#[test]
fn ratings_table_keeps_its_widths_and_words() {
    let doc = block(RATINGS_TABLE).document;
    for needle in [
        "width=\"600\"",
        "width=\"430\"",
        "width:430px",
        "<th>Outperform</th>",
        "<th>Hold</th>",
        "<th>Underperform</th>",
        "<th>Account(s)</th>",
        "<td>GOOGL@NASDAQ</td>",
        "<td>U****819</td>",
        ">Unsubscribe</a>",
        ".rt td,.rt th{padding:6px 8px",
    ] {
        assert!(doc.contains(needle), "missing {needle:?} in {doc}");
    }
    assert!(!doc.replace(BASE_STYLE, "").contains("overflow-wrap:anywhere"));
}

#[test]
fn wide_table_keeps_its_fixed_width() {
    let doc = block(WIDE_TABLE).document;
    for needle in ["width=\"1100\"", "width:1100px", "white-space:nowrap", "<th>Commission</th>"] {
        assert!(doc.contains(needle), "missing {needle:?} in {doc}");
    }
}
