//! Accessibility attributes: a fixed safe subset of `role` and `aria-*`
//! survives sanitizing; everything else is dropped.

mod common;
use common::{block, body_lower};

/// Renders `html` and returns the lowercased body.
fn body(html: &str) -> String {
    body_lower(&block(html).document)
}

#[test]
fn presentation_role_on_a_table_survives() {
    let out = body("<table role=\"presentation\"><tr><td>x</td></tr></table>");
    assert!(out.contains("<table role=\"presentation\""), "{out}");
}

#[test]
fn every_listed_role_survives_case_insensitively_and_trimmed() {
    for role in [
        "presentation",
        "none",
        "img",
        "heading",
        "list",
        "listitem",
        "separator",
        "article",
        "note",
        "group",
        "region",
        "banner",
        "contentinfo",
        "main",
        "navigation",
        "button",
        "link",
        "table",
        "row",
        "cell",
        "columnheader",
        "rowheader",
    ] {
        let out = body(&format!("<div role=\" {} \">x</div>", role.to_uppercase()));
        assert!(out.contains(&format!("role=\"{role}\"")), "{role}: {out}");
    }
}

#[test]
fn unknown_roles_are_dropped() {
    for role in ["alert", "dialog", "application", "textbox", "", "presentation bogus", "bogus presentation"] {
        let out = body(&format!("<div role=\"{role}\">x</div>"));
        assert!(!out.contains("role"), "{role}: {out}");
        assert!(out.contains(">x</div>"), "{role}: {out}");
    }
}

#[test]
fn several_known_roles_are_kept_as_one_normalised_value() {
    let out = body("<div role=\"Presentation  none\">x</div>");
    assert!(out.contains("role=\"presentation none\""), "{out}");
}

#[test]
fn role_does_not_let_an_event_handler_through() {
    let out = body("<table role=\"presentation\" onclick=\"alert(1)\"><tr><td>x</td></tr></table>");
    assert!(out.contains("role=\"presentation\""), "{out}");
    assert!(!out.contains("onclick"), "{out}");
    assert!(!out.contains("alert"), "{out}");
}

#[test]
fn aria_hidden_keeps_only_true_and_false() {
    assert!(body("<span aria-hidden=\"true\">x</span>").contains("aria-hidden=\"true\""));
    assert!(body("<span aria-hidden=\"FALSE\">x</span>").contains("aria-hidden=\"false\""));
    for value in ["yes", "1", "", "true false", "undefined"] {
        let out = body(&format!("<span aria-hidden=\"{value}\">x</span>"));
        assert!(!out.contains("aria-hidden"), "{value}: {out}");
    }
}

#[test]
fn aria_label_is_kept_on_other_elements() {
    let out = body("<img alt=\"\" aria-label=\"Company logo\"><div aria-label=\"Footer\">x</div>");
    assert!(out.contains("aria-label=\"company logo\"") || out.contains("aria-label=\"Company logo\""), "{out}");
    assert!(out.contains("aria-label=\"footer\""), "{out}");
}

#[test]
fn aria_label_is_capped_at_500_characters() {
    let long = "é".repeat(800);
    let doc = block(&format!("<div aria-label=\"{long}\">x</div>")).document;
    let start = doc.find("aria-label=\"").expect("kept") + "aria-label=\"".len();
    let value = &doc[start..start + doc[start..].find('"').expect("closed")];
    assert_eq!(value.chars().count(), 500);
}

#[test]
fn aria_label_loses_control_characters() {
    let doc = block("<div aria-label=\"a&#x1;b&#x7;c&#x200B;d\r\ne\tf\">x</div>").document;
    assert!(doc.contains("aria-label=\"abcd"), "{doc}");
    assert!(!doc.contains('\u{1}') && !doc.contains('\u{7}'), "{doc:?}");
    assert!(!doc.contains("abcd\r"), "{doc:?}");
}

#[test]
fn blank_aria_label_is_dropped() {
    let out = body("<div aria-label=\" \u{1} \">x</div>");
    assert!(!out.contains("aria-label"), "{out}");
}

#[test]
fn aria_label_is_dropped_on_links_only() {
    let out = body("<a href=\"https://example.com/\" aria-label=\"Not what it says\">Visible</a>");
    assert!(!out.contains("aria-label"), "{out}");
    assert!(out.contains("visible</a>"), "{out}");
    let out = body("<a href=\"https://example.com/\" aria-hidden=\"true\" role=\"button\">x</a>");
    assert!(out.contains("aria-hidden=\"true\"") && out.contains("role=\"button\""), "{out}");
}

#[test]
fn aria_level_is_an_integer_from_one_to_six() {
    for level in ["1", "2", "6", " 3 "] {
        let out = body(&format!("<div role=\"heading\" aria-level=\"{level}\">x</div>"));
        assert!(out.contains(&format!("aria-level=\"{}\"", level.trim())), "{level}: {out}");
    }
    for level in ["0", "7", "-1", "1.5", "two", "", "+2", "99999999999999999999"] {
        let out = body(&format!("<div role=\"heading\" aria-level=\"{level}\">x</div>"));
        assert!(!out.contains("aria-level"), "{level}: {out}");
    }
}

#[test]
fn other_aria_attributes_are_dropped() {
    let out = body(
        "<div aria-describedby=\"a\" aria-labelledby=\"a\" aria-live=\"polite\" aria-expanded=\"true\" \
         aria-controls=\"a\" aria-owns=\"a\" aria-haspopup=\"true\" aria-current=\"page\" aria-busy=\"true\" \
         aria-roledescription=\"x\" id=\"a\">x</div>",
    );
    assert!(!out.contains("aria-"), "{out}");
}

#[test]
fn aria_markup_renders_inside_a_complete_document() {
    // The attributes also sit inside the wrapper document, not only a fragment.
    let doc = block("<table role=\"presentation\"><tr><td aria-hidden=\"true\">x</td></tr></table>").document;
    assert!(doc.contains("role=\"presentation\""));
}
