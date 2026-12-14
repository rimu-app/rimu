//! Building the iTIP REPLY, and finding the user among the attendees.

mod common;

use common::{event, fixture, utc};
use rimu_calendar::{attendee_match, build_reply, parse_invite, Answer, InviteError, Method, PartStat};

/// A fixed DTSTAMP for the replies: 2026-12-13 12:34:56 UTC.
fn stamp() -> i64 {
    utc(2026, 12, 13, 12, 34) + 56
}

/// Build a reply to a fixture, failing the test on error.
fn reply_to(name: &str, email: &str, display: Option<&str>, answer: Answer) -> String {
    build_reply(&fixture(name), email, display, answer, stamp()).unwrap_or_else(|error| panic!("{name}: {error}"))
}

/// Unfolded content lines of `ics` (CRLF line ends, folded with a space).
fn unfolded(ics: &str) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for line in ics.split("\r\n") {
        if let Some(rest) = line.strip_prefix(' ') {
            lines.last_mut().expect("a line before a continuation").push_str(rest);
        } else if !line.is_empty() {
            lines.push(line.to_string());
        }
    }
    lines
}

/// The lines of `ics` whose property name is `name`, outside `VTIMEZONE`
/// blocks.
fn named(ics: &str, name: &str) -> Vec<String> {
    let mut in_zone = false;
    let mut found = Vec::new();
    for line in unfolded(ics) {
        match line.as_str() {
            "BEGIN:VTIMEZONE" => in_zone = true,
            "END:VTIMEZONE" => in_zone = false,
            _ => {}
        }
        if !in_zone && line.split([';', ':']).next().is_some_and(|n| n.eq_ignore_ascii_case(name)) {
            found.push(line);
        }
    }
    found
}

/// Assert that `ics` uses only CRLF line ends and no line is longer than
/// 75 octets.
fn assert_well_formed(ics: &str) {
    assert!(ics.ends_with("\r\n"));
    assert!(!ics.replace("\r\n", "").contains(['\r', '\n']), "bare CR or LF");
    for line in ics.split("\r\n") {
        assert!(line.len() <= 75, "line of {} octets: {line:?}", line.len());
    }
}

#[test]
fn reply_to_google_invite() {
    let reply = reply_to("google_request_utc.ics", "gleb@example.org", Some("Gleb Vodovozov"), Answer::Accepted);
    assert_well_formed(&reply);
    let lines = unfolded(&reply);
    assert_eq!(lines.first().map(String::as_str), Some("BEGIN:VCALENDAR"));
    assert_eq!(lines.last().map(String::as_str), Some("END:VCALENDAR"));
    assert!(lines.contains(&"PRODID:-//Rimu//Mail//EN".to_string()));
    assert!(lines.contains(&"VERSION:2.0".to_string()));
    assert_eq!(named(&reply, "METHOD"), ["METHOD:REPLY"]);
    assert_eq!(named(&reply, "UID"), ["UID:5q2h9v7k1m3n8b4c6x0z2a4s6d@google.com"]);
    assert_eq!(named(&reply, "SEQUENCE"), ["SEQUENCE:0"]);
    assert_eq!(named(&reply, "DTSTART"), ["DTSTART:20261215T150000Z"]);
    assert_eq!(named(&reply, "DTEND"), ["DTEND:20261215T153000Z"]);
    assert_eq!(named(&reply, "SUMMARY"), ["SUMMARY:Q1 planning"]);
    assert_eq!(named(&reply, "ORGANIZER"), ["ORGANIZER;CN=Maya Lindqvist:mailto:maya.lindqvist@example.com"]);
    assert_eq!(named(&reply, "ATTENDEE"), ["ATTENDEE;PARTSTAT=ACCEPTED;CN=\"Gleb Vodovozov\":mailto:gleb@example.org"]);
    assert_eq!(named(&reply, "DTSTAMP"), ["DTSTAMP:20261213T123456Z"]);
    assert!(named(&reply, "DESCRIPTION").is_empty());
    assert!(named(&reply, "LOCATION").is_empty());
    assert!(named(&reply, "X-GOOGLE-CONFERENCE").is_empty());
    assert!(named(&reply, "RECURRENCE-ID").is_empty());
    assert!(named(&reply, "BEGIN").iter().all(|line| line == "BEGIN:VCALENDAR" || line == "BEGIN:VEVENT"));

    // The reply reads back with our own parser.
    let parsed = parse_invite(reply.as_bytes()).expect("reply parses");
    assert_eq!(parsed.method, Method::Reply);
    assert_eq!(parsed.uid, "5q2h9v7k1m3n8b4c6x0z2a4s6d@google.com");
    assert_eq!(parsed.attendees.len(), 1);
    assert_eq!(parsed.attendees[0].partstat, PartStat::Accepted);
    assert_eq!(parsed.attendees[0].person.email, "gleb@example.org");
    assert_eq!(parsed.attendees[0].person.name.as_deref(), Some("Gleb Vodovozov"));
    assert_eq!(parsed.organizer.map(|p| p.email).as_deref(), Some("maya.lindqvist@example.com"));
    assert_eq!(parsed.dtstamp_utc_seconds, Some(stamp()));
    assert_eq!(parsed.start, parse_invite(&fixture("google_request_utc.ics")).expect("parses").start);
}

#[test]
fn every_answer() {
    for (answer, value) in
        [(Answer::Accepted, "ACCEPTED"), (Answer::Tentative, "TENTATIVE"), (Answer::Declined, "DECLINED")]
    {
        let reply = reply_to("google_request_utc.ics", "gleb@example.org", None, answer);
        assert_eq!(named(&reply, "ATTENDEE"), [format!("ATTENDEE;PARTSTAT={value}:mailto:gleb@example.org")]);
        assert_eq!(answer.partstat_value(), value);
    }
}

#[test]
fn email_is_written_exactly_as_given() {
    let reply = reply_to("google_request_utc.ics", "Gleb@Example.org", None, Answer::Declined);
    assert_eq!(named(&reply, "ATTENDEE"), ["ATTENDEE;PARTSTAT=DECLINED:mailto:Gleb@Example.org"]);
}

#[test]
fn reply_to_outlook_invite_copies_its_vtimezone() {
    let reply = reply_to("outlook_request.ics", "gleb@example.org", Some("Vodovozov, Gleb"), Answer::Tentative);
    assert_well_formed(&reply);
    assert_eq!(named(&reply, "DTSTART"), ["DTSTART;TZID=Pacific Standard Time:20261215T090000"]);
    assert_eq!(named(&reply, "DTEND"), ["DTEND;TZID=Pacific Standard Time:20261215T100000"]);
    assert_eq!(named(&reply, "ORGANIZER"), ["ORGANIZER;CN=\"Okafor, Chinedu\":mailto:Chinedu.Okafor@contoso.com"]);
    assert_eq!(
        named(&reply, "ATTENDEE"),
        ["ATTENDEE;PARTSTAT=TENTATIVE;CN=\"Vodovozov, Gleb\":mailto:gleb@example.org"]
    );
    assert_eq!(named(&reply, "SUMMARY"), ["SUMMARY;LANGUAGE=en-US:Migration review – größere Änderungen"]);
    // The long UID was unfolded and is folded again.
    assert_eq!(
        named(&reply, "UID"),
        ["UID:040000008200E00074C5B7101A82E00800000000D0A2F3B1C26DDB01000000000000000010000000E8E5A64D1C1B0A4F8C1A2B3C4D5E6F70"]
    );
    let lines = unfolded(&reply);
    let begin = lines.iter().position(|l| l == "BEGIN:VTIMEZONE").expect("VTIMEZONE copied");
    let end = lines.iter().position(|l| l == "END:VTIMEZONE").expect("VTIMEZONE closed");
    let event = lines.iter().position(|l| l == "BEGIN:VEVENT").expect("event");
    assert!(begin < end && end < event);
    assert_eq!(lines[begin + 1], "TZID:Pacific Standard Time");
    assert!(lines[begin..end].contains(&"RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=2SU;BYMONTH=3".to_string()));
    assert!(named(&reply, "BEGIN").iter().all(|l| l != "BEGIN:VALARM"));
    assert!(named(&reply, "DESCRIPTION").is_empty());
    assert!(named(&reply, "X-MICROSOFT-CDO-OWNERAPPTID").is_empty());

    let parsed = parse_invite(reply.as_bytes()).expect("reply parses");
    assert_eq!(parsed.start, parse_invite(&fixture("outlook_request.ics")).expect("parses").start);
}

#[test]
fn reply_to_an_instance_keeps_its_recurrence_id() {
    let reply = reply_to("lone_instance.ics", "gleb@example.org", None, Answer::Accepted);
    assert_eq!(named(&reply, "RECURRENCE-ID"), ["RECURRENCE-ID;TZID=Europe/Berlin:20261216T100000"]);
    assert_eq!(named(&reply, "SEQUENCE"), ["SEQUENCE:2"]);
    // No VTIMEZONE in the original: none in the reply.
    assert!(!reply.contains("VTIMEZONE"));
    let parsed = parse_invite(reply.as_bytes()).expect("reply parses");
    assert_eq!(parsed.recurrence_id.as_deref(), Some("20261216T100000"));
    assert_eq!(parsed.sequence, 2);
}

#[test]
fn reply_with_duration_and_only_the_needed_zone() {
    let extra = "BEGIN:VTIMEZONE\nTZID:Unused/Zone\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0100\n\
        TZOFFSETTO:+0100\nEND:STANDARD\nEND:VTIMEZONE\n";
    let reply = build_reply(
        &fixture("fastmail_request.ics").into_iter().collect::<Vec<u8>>(),
        "gleb@example.org",
        Some("Gleb"),
        Answer::Accepted,
        stamp(),
    )
    .expect("builds");
    assert_eq!(named(&reply, "DURATION"), ["DURATION:PT2H30M"]);
    let zone_ids: Vec<String> = unfolded(&reply).into_iter().filter(|line| line.starts_with("TZID:")).collect();
    assert_eq!(zone_ids, ["TZID:Australia/Melbourne"]);

    let with_unused = common::calendar(extra, "DTSTART:20260101T100000Z\nSUMMARY:x");
    let reply = build_reply(&with_unused, "gleb@example.org", None, Answer::Accepted, stamp()).expect("builds");
    assert!(!reply.contains("VTIMEZONE"));
}

#[test]
fn display_name_is_quoted_and_cleaned() {
    let reply = build_reply(
        &fixture("google_request_utc.ics"),
        "gleb@example.org",
        Some("Gleb \"the\" V.\r\nATTENDEE;PARTSTAT=ACCEPTED:mailto:evil@example.com"),
        Answer::Accepted,
        stamp(),
    )
    .expect("builds");
    assert_well_formed(&reply);
    let attendees = named(&reply, "ATTENDEE");
    assert_eq!(attendees.len(), 1);
    assert_eq!(
        attendees[0],
        "ATTENDEE;PARTSTAT=ACCEPTED;CN=\"Gleb ^'the^' V. ATTENDEE;PARTSTAT=ACCEPTED:mailto:evil@example.com\":mailto:gleb@example.org"
    );
    let parsed = parse_invite(reply.as_bytes()).expect("reply parses");
    assert_eq!(parsed.attendees.len(), 1);
    assert_eq!(parsed.attendees[0].person.email, "gleb@example.org");
    assert_eq!(
        parsed.attendees[0].person.name.as_deref(),
        Some("Gleb \"the\" V. ATTENDEE;PARTSTAT=ACCEPTED:mailto:evil@example.com")
    );
}

#[test]
fn empty_display_name_is_left_out() {
    let reply = build_reply(
        &fixture("google_request_utc.ics"),
        "gleb@example.org",
        Some(" \u{202E} "),
        Answer::Accepted,
        stamp(),
    )
    .expect("builds");
    assert_eq!(named(&reply, "ATTENDEE"), ["ATTENDEE;PARTSTAT=ACCEPTED:mailto:gleb@example.org"]);
}

#[test]
fn unusable_attendee_address_is_refused() {
    for email in ["", "gleb@example.org\r\nATTENDEE:mailto:x@y", "two words@example.org", "no-at-sign"] {
        assert_eq!(
            build_reply(&fixture("google_request_utc.ics"), email, None, Answer::Accepted, stamp()),
            Err(InviteError::UnsafeValue),
            "{email:?}"
        );
    }
}

#[test]
fn reply_to_unreadable_invite_is_an_error() {
    assert_eq!(
        build_reply(b"nonsense", "gleb@example.org", None, Answer::Accepted, stamp()),
        Err(InviteError::NotCalendar)
    );
    assert_eq!(
        build_reply(&event("SUMMARY:no start"), "gleb@example.org", None, Answer::Accepted, stamp()),
        Err(InviteError::BadStart)
    );
}

#[test]
fn copied_line_with_a_bare_carriage_return_is_refused() {
    let ics = b"BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VEVENT\nUID:u\nDTSTART:20260101T100000Z\nSUMMARY:a\rMETHOD:PUBLISH\nEND:VEVENT\nEND:VCALENDAR\n";
    assert_eq!(build_reply(ics, "gleb@example.org", None, Answer::Accepted, stamp()), Err(InviteError::UnsafeValue));
}

#[test]
fn long_lines_fold_without_splitting_characters() {
    let summary = "Überprüfung ".repeat(30);
    let ics = event(&format!("DTSTART:20260101T100000Z\nSUMMARY:{summary}"));
    let name = "Zoë ".repeat(25);
    let reply = build_reply(&ics, "gleb@example.org", Some(&name), Answer::Accepted, stamp()).expect("builds");
    assert_well_formed(&reply);
    // Every physical line is valid UTF-8 on its own.
    for line in reply.as_bytes().split(|&b| b == b'\n') {
        assert!(std::str::from_utf8(line).is_ok());
    }
    assert_eq!(named(&reply, "SUMMARY"), [format!("SUMMARY:{summary}")]);
}

#[test]
fn attendee_match_across_addresses_and_case() {
    let invite = parse_invite(&fixture("google_request_utc.ics")).expect("parses");
    let me = attendee_match(&invite, &["someone@else.example", " GLEB@example.ORG "]).expect("found");
    assert_eq!(me.person.email, "gleb@example.org");
    let first = attendee_match(&invite, &["tomas@example.net", "gleb@example.org"]).expect("found");
    // The invitation's order decides, not the order of the user's addresses.
    assert_eq!(first.person.email, "gleb@example.org");
    assert!(attendee_match(&invite, &["nobody@example.org"]).is_none());
    assert!(attendee_match(&invite, &[]).is_none());
}
