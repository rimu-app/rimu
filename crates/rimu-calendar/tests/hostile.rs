//! Hostile or careless text is cleaned before it reaches the card.

mod common;

use common::event;
use rimu_calendar::{parse_invite, MAX_LOCATION_CHARS, MAX_NAME_CHARS, MAX_SUMMARY_CHARS};

#[test]
fn bidi_and_invisible_characters_are_removed() {
    let invite = parse_invite(&event(
        "DTSTART:20260101T100000Z\n\
         SUMMARY:Pay \u{202E}fdp.exe\u{202C} invoice\u{200B}\u{2066}now\u{2069}\u{FEFF}\u{00AD}\u{E0041}\n\
         LOCATION:\u{200F}Room\u{061C} 1\n\
         ORGANIZER;CN=\"Boss\u{202E}ssoB\":mailto:boss@example.com",
    ))
    .expect("parses");
    assert_eq!(invite.summary, "Pay fdp.exe invoicenow");
    assert_eq!(invite.location.as_deref(), Some("Room 1"));
    assert_eq!(invite.organizer.and_then(|p| p.name).as_deref(), Some("BossssoB"));
}

#[test]
fn joiners_needed_by_scripts_and_emoji_are_kept() {
    let invite =
        parse_invite(&event("DTSTART:20260101T100000Z\nSUMMARY:می\u{200C}خواهم 👩\u{200D}💻")).expect("parses");
    assert_eq!(invite.summary, "می\u{200C}خواهم 👩\u{200D}💻");
}

#[test]
fn escapes_and_control_characters() {
    let invite = parse_invite(&event(
        "DTSTART:20260101T100000Z\nSUMMARY:Line one\\nLine two\\, \\;semi\\\\slash\\N\ttab\u{7}bell\u{2028}sep",
    ))
    .expect("parses");
    assert_eq!(invite.summary, "Line one Line two, ;semi\\slash tabbell sep");
}

#[test]
fn very_long_text_is_capped() {
    let long = "é".repeat(5000);
    let invite = parse_invite(&event(&format!(
        "DTSTART:20260101T100000Z\nSUMMARY:{long}\nLOCATION:{long}\nORGANIZER;CN={long}:mailto:a@example.com"
    )))
    .expect("parses");
    assert_eq!(invite.summary.chars().count(), MAX_SUMMARY_CHARS);
    assert_eq!(invite.location.map(|l| l.chars().count()), Some(MAX_LOCATION_CHARS));
    assert_eq!(invite.organizer.and_then(|p| p.name).map(|n| n.chars().count()), Some(MAX_NAME_CHARS));
}

#[test]
fn line_break_in_a_name_does_not_create_an_attendee() {
    // A caret-encoded line break (RFC 6868) inside CN, and a literal CRLF
    // that ends the quoted value early.
    let invite = parse_invite(&event(
        "DTSTART:20260101T100000Z\n\
         ATTENDEE;CN=\"Eve^nATTENDEE:mailto:mallory@example.com\":mailto:eve@example.com\n\
         ATTENDEE;CN=\"Bob\r\nX-INJECTED:1\":mailto:bob@example.com",
    ))
    .expect("parses");
    assert_eq!(invite.attendees.len(), 1);
    assert_eq!(invite.attendees[0].person.email, "eve@example.com");
    assert_eq!(invite.attendees[0].person.name.as_deref(), Some("Eve ATTENDEE:mailto:mallory@example.com"));
}

#[test]
fn addresses_with_spaces_or_controls_are_skipped() {
    let invite = parse_invite(&event(
        "DTSTART:20260101T100000Z\n\
         ATTENDEE:mailto:a b@example.com\n\
         ATTENDEE:mailto:a\u{1}b@example.com\n\
         ATTENDEE:mailto:\u{202E}x@example.com\n\
         ATTENDEE:mailto:@example.com\n\
         ATTENDEE:mailto:user@\n\
         ORGANIZER:mailto:<boss@example.com>",
    ))
    .expect("parses");
    assert!(invite.attendees.is_empty());
    assert_eq!(invite.organizer, None);
}

#[test]
fn deep_nesting_is_survived() {
    let mut props = String::from("DTSTART:20260101T100000Z\nSUMMARY:deep");
    for _ in 0..10_000 {
        props.push_str("\nBEGIN:X-NEST");
    }
    let invite = parse_invite(&event(&props)).expect("parses");
    assert_eq!(invite.summary, "deep");
}
