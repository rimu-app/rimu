//! Reading invitations in the shapes real calendar programs send.

mod common;

use common::{event, fixture, utc};
use rimu_calendar::{
    attendee_match, parse_invite, Attendee, EventTime, Invite, InviteError, Method, PartStat, Person, Repeat,
};

/// Parse a fixture, failing the test on error.
fn parse_fixture(name: &str) -> Invite {
    parse_invite(&fixture(name)).unwrap_or_else(|error| panic!("{name}: {error}"))
}

/// The attendee with `email`, failing the test when absent.
fn attendee<'a>(invite: &'a Invite, email: &str) -> &'a Attendee {
    invite.attendees.iter().find(|a| a.person.email == email).unwrap_or_else(|| panic!("no attendee {email}"))
}

#[test]
fn google_request_in_utc() {
    let invite = parse_fixture("google_request_utc.ics");
    assert_eq!(invite.method, Method::Request);
    assert_eq!(invite.uid, "5q2h9v7k1m3n8b4c6x0z2a4s6d@google.com");
    assert_eq!(invite.sequence, 0);
    assert_eq!(invite.recurrence_id, None);
    assert_eq!(invite.summary, "Q1 planning");
    assert_eq!(invite.location.as_deref(), Some("Room 4.12 (Sauna), Building B"));
    assert_eq!(invite.start, EventTime::Instant { utc_seconds: utc(2026, 12, 15, 15, 0), tzid: None });
    assert_eq!(invite.end, Some(EventTime::Instant { utc_seconds: utc(2026, 12, 15, 15, 30), tzid: None }));
    assert_eq!(invite.repeat, None);
    assert_eq!(
        invite.organizer,
        Some(Person { email: "maya.lindqvist@example.com".into(), name: Some("Maya Lindqvist".into()) })
    );
    assert_eq!(invite.attendees.len(), 3);
    let me = attendee(&invite, "gleb@example.org");
    assert_eq!(me.partstat, PartStat::NeedsAction);
    assert!(me.rsvp);
    assert!(!me.role_optional);
    assert_eq!(me.person.name.as_deref(), Some("gleb@example.org"));
    let tomas = attendee(&invite, "tomas@example.net");
    assert_eq!(tomas.person.name.as_deref(), Some("Tomás Ruiz"));
    assert_eq!(tomas.partstat, PartStat::Tentative);
    assert!(tomas.role_optional);
    assert_eq!(attendee(&invite, "maya.lindqvist@example.com").partstat, PartStat::Accepted);
    assert!(!invite.cancelled);
    assert_eq!(invite.dtstamp_utc_seconds, Some(utc(2026, 12, 10, 9, 15) + 12));
}

#[test]
fn google_request_with_iana_zone_and_weekly_rule() {
    let invite = parse_fixture("google_tz_berlin.ics");
    // 10:00 in Berlin summer time is 08:00 UTC.
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 7, 6, 8, 0), tzid: Some("Europe/Berlin".into()) }
    );
    assert_eq!(
        invite.end,
        Some(EventTime::Instant { utc_seconds: utc(2026, 7, 6, 8, 45), tzid: Some("Europe/Berlin".into()) })
    );
    assert_eq!(invite.repeat, Some(Repeat::Phrase("Repeats weekly on Monday and Wednesday".into())));
    assert_eq!(invite.summary, "Standup");
}

#[test]
fn outlook_request_with_windows_zone() {
    let invite = parse_fixture("outlook_request.ics");
    assert_eq!(invite.method, Method::Request);
    assert_eq!(
        invite.uid,
        "040000008200E00074C5B7101A82E00800000000D0A2F3B1C26DDB01000000000000000010000000E8E5A64D1C1B0A4F8C1A2B3C4D5E6F70"
    );
    assert_eq!(invite.summary, "Migration review – größere Änderungen");
    // 09:00 Pacific Standard Time in December is 17:00 UTC.
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 12, 15, 17, 0), tzid: Some("America/Los_Angeles".into()) }
    );
    assert_eq!(
        invite.end,
        Some(EventTime::Instant { utc_seconds: utc(2026, 12, 15, 18, 0), tzid: Some("America/Los_Angeles".into()) })
    );
    assert_eq!(
        invite.organizer,
        Some(Person { email: "chinedu.okafor@contoso.com".into(), name: Some("Okafor, Chinedu".into()) })
    );
    assert_eq!(invite.location.as_deref(), Some("Microsoft Teams Meeting; Conf Room Rainier (12)"));
    let me = attendee(&invite, "gleb@example.org");
    assert_eq!(me.person.name.as_deref(), Some("Vodovozov, Gleb"));
    assert!(me.rsvp);
    let linh = attendee(&invite, "linh.ngo@contoso.com");
    assert_eq!(linh.person.name.as_deref(), Some("Ngo, Linh"));
    assert!(linh.role_optional);
    assert_eq!(attendee(&invite, "rainier@contoso.com").person.name.as_deref(), Some("Conf Room Rainier (12)"));
}

#[test]
fn apple_request_with_iana_zone() {
    let invite = parse_fixture("apple_request.ics");
    // 18:30 in New York in December (EST, -05:00) is 23:30 UTC.
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 12, 18, 23, 30), tzid: Some("America/New_York".into()) }
    );
    assert_eq!(invite.summary, "Dinner 🍕");
    assert_eq!(invite.location.as_deref(), Some("Joe’s Pizza 7 Carmine St, New York, NY 10014, United States"));
    assert_eq!(
        invite.organizer,
        Some(Person { email: "priya@icloud.example".into(), name: Some("Priya Natarajan".into()) })
    );
    // `MAILTO:` in capitals is stripped too.
    assert_eq!(attendee(&invite, "priya@icloud.example").partstat, PartStat::Accepted);
    assert_eq!(attendee(&invite, "gleb@example.org").person.name.as_deref(), Some("Gleb Vodovozov"));
}

#[test]
fn fastmail_request_with_duration() {
    let invite = parse_fixture("fastmail_request.ics");
    assert_eq!(invite.sequence, 1);
    // 19:00 in Melbourne in December (AEDT, +11:00) is 08:00 UTC.
    let start = utc(2026, 12, 20, 8, 0);
    let zone = Some("Australia/Melbourne".to_string());
    assert_eq!(invite.start, EventTime::Instant { utc_seconds: start, tzid: zone.clone() });
    assert_eq!(invite.end, Some(EventTime::Instant { utc_seconds: start + 9000, tzid: zone }));
    assert_eq!(invite.organizer.as_ref().map(|p| p.email.as_str()), Some("sam@fastmail.example"));
    assert_eq!(invite.attendees.len(), 2);
}

#[test]
fn all_day_single() {
    let invite = parse_fixture("allday_single.ics");
    assert_eq!(invite.start, EventTime::AllDay { year: 2026, month: 12, day: 24 });
    // DTEND is exclusive; the card gets the last day.
    assert_eq!(invite.end, Some(EventTime::AllDay { year: 2026, month: 12, day: 24 }));
}

#[test]
fn all_day_multi_day_across_new_year() {
    let invite = parse_fixture("allday_multi.ics");
    assert_eq!(invite.start, EventTime::AllDay { year: 2026, month: 12, day: 28 });
    assert_eq!(invite.end, Some(EventTime::AllDay { year: 2027, month: 1, day: 1 }));
}

#[test]
fn all_day_without_end_is_one_day() {
    let invite = parse_invite(&event("DTSTART;VALUE=DATE:20260301\nSUMMARY:Birthday")).expect("parses");
    assert_eq!(invite.end, Some(EventTime::AllDay { year: 2026, month: 3, day: 1 }));
}

#[test]
fn all_day_with_duration() {
    let invite = parse_invite(&event("DTSTART;VALUE=DATE:20260301\nDURATION:P3D")).expect("parses");
    assert_eq!(invite.end, Some(EventTime::AllDay { year: 2026, month: 3, day: 3 }));
}

#[test]
fn all_day_date_without_value_parameter() {
    let invite = parse_invite(&event("DTSTART:20260301\nDTEND:20260302")).expect("parses");
    assert_eq!(invite.start, EventTime::AllDay { year: 2026, month: 3, day: 1 });
    assert_eq!(invite.end, Some(EventTime::AllDay { year: 2026, month: 3, day: 1 }));
}

#[test]
fn floating_time() {
    let invite = parse_invite(&event("DTSTART:20260410T083000\nDTEND:20260410T093000")).expect("parses");
    assert_eq!(invite.start, EventTime::Floating { year: 2026, month: 4, day: 10, hour: 8, minute: 30 });
    assert_eq!(invite.end, Some(EventTime::Floating { year: 2026, month: 4, day: 10, hour: 9, minute: 30 }));
}

#[test]
fn duration_instead_of_end() {
    let invite = parse_invite(&event("DTSTART:20260410T083000Z\nDURATION:PT1H15M")).expect("parses");
    assert_eq!(invite.end, Some(EventTime::Instant { utc_seconds: utc(2026, 4, 10, 9, 45), tzid: None }));
}

#[test]
fn duration_of_days_keeps_local_time_over_a_clock_change() {
    // 28 March 2026 10:00 Berlin (CET) plus one day is 29 March 10:00 (CEST).
    let invite = parse_invite(&event("DTSTART;TZID=Europe/Berlin:20260328T100000\nDURATION:P1D")).expect("parses");
    assert_eq!(
        invite.end,
        Some(EventTime::Instant { utc_seconds: utc(2026, 3, 29, 8, 0), tzid: Some("Europe/Berlin".into()) })
    );
}

#[test]
fn floating_with_duration() {
    let invite = parse_invite(&event("DTSTART:20260410T233000\nDURATION:PT1H")).expect("parses");
    assert_eq!(invite.end, Some(EventTime::Floating { year: 2026, month: 4, day: 11, hour: 0, minute: 30 }));
}

#[test]
fn timed_event_without_end() {
    let invite = parse_invite(&event("DTSTART:20260410T083000Z")).expect("parses");
    assert_eq!(invite.end, None);
}

#[test]
fn end_before_start_is_dropped() {
    let invite = parse_invite(&event("DTSTART:20260410T083000Z\nDTEND:20260410T073000Z")).expect("parses");
    assert_eq!(invite.end, None);
}

#[test]
fn update_with_higher_sequence() {
    let first =
        parse_invite(&event("UID:meeting-7\nSEQUENCE:0\nDTSTART:20260410T083000Z\nSUMMARY:Sync")).expect("parses");
    let update =
        parse_invite(&event("UID:meeting-7\nSEQUENCE:3\nDTSTART:20260410T093000Z\nSUMMARY:Sync")).expect("parses");
    assert_eq!(first.uid, update.uid);
    assert_eq!(update.sequence, 3);
    assert!(update.sequence > first.sequence);
}

#[test]
fn unreadable_sequence_is_zero() {
    let invite = parse_invite(&event("SEQUENCE:many\nDTSTART:20260410T083000Z")).expect("parses");
    assert_eq!(invite.sequence, 0);
}

#[test]
fn cancel() {
    let invite = parse_fixture("cancel.ics");
    assert_eq!(invite.method, Method::Cancel);
    assert!(invite.cancelled);
    assert_eq!(invite.sequence, 1);
    // W. Europe Standard Time, no VTIMEZONE: 09:00 CET is 08:00 UTC.
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 12, 15, 8, 0), tzid: Some("Europe/Berlin".into()) }
    );
}

#[test]
fn status_cancelled_in_a_request() {
    let invite = parse_invite(&event("DTSTART:20260410T083000Z\nSTATUS:CANCELLED")).expect("parses");
    assert_eq!(invite.method, Method::Request);
    assert!(invite.cancelled);
}

#[test]
fn reply() {
    let invite = parse_fixture("reply.ics");
    assert_eq!(invite.method, Method::Reply);
    assert_eq!(invite.attendees.len(), 1);
    assert_eq!(invite.attendees[0].partstat, PartStat::Declined);
    assert_eq!(invite.attendees[0].person.name.as_deref(), Some("Maya Lindqvist"));
}

#[test]
fn publish_and_missing_method() {
    let invite = parse_fixture("publish_no_method.ics");
    assert_eq!(invite.method, Method::Publish);
    assert_eq!(invite.organizer, None);
    assert!(invite.attendees.is_empty());
    assert_eq!(invite.location.as_deref(), Some("Online"));
    let explicit = String::from_utf8(fixture("publish_no_method.ics"))
        .expect("utf-8")
        .replace("VERSION:2.0\n", "VERSION:2.0\nMETHOD:PUBLISH\n");
    assert_eq!(parse_invite(explicit.as_bytes()).expect("parses").method, Method::Publish);
}

#[test]
fn other_methods() {
    for (value, method) in [("COUNTER", Method::Counter), ("REFRESH", Method::Other), ("add", Method::Other)] {
        let ics = String::from_utf8(event("DTSTART:20260410T083000Z")).expect("utf-8");
        let ics = ics.replace("METHOD:REQUEST", &format!("METHOD:{value}"));
        assert_eq!(parse_invite(ics.as_bytes()).expect("parses").method, method, "{value}");
    }
}

#[test]
fn every_partstat() {
    let ics = event(
        "DTSTART:20260410T083000Z\n\
         ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:a@x.example\n\
         ATTENDEE;PARTSTAT=accepted:mailto:b@x.example\n\
         ATTENDEE;PARTSTAT=TENTATIVE:mailto:c@x.example\n\
         ATTENDEE;PARTSTAT=DECLINED:mailto:d@x.example\n\
         ATTENDEE;PARTSTAT=DELEGATED:mailto:e@x.example\n\
         ATTENDEE;PARTSTAT=COMPLETED:mailto:f@x.example\n\
         ATTENDEE:mailto:g@x.example",
    );
    let invite = parse_invite(&ics).expect("parses");
    let statuses: Vec<PartStat> = invite.attendees.iter().map(|a| a.partstat).collect();
    assert_eq!(
        statuses,
        [
            PartStat::NeedsAction,
            PartStat::Accepted,
            PartStat::Tentative,
            PartStat::Declined,
            PartStat::Delegated,
            PartStat::Other,
            PartStat::NeedsAction,
        ]
    );
}

#[test]
fn master_is_preferred_over_an_exception() {
    let invite = parse_fixture("recurring_with_exception.ics");
    assert_eq!(invite.recurrence_id, None);
    assert_eq!(invite.summary, "1:1");
    assert_eq!(invite.sequence, 1);
    assert_eq!(invite.repeat, Some(Repeat::Phrase("Repeats weekly on Wednesday".into())));
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 12, 9, 9, 0), tzid: Some("Europe/Berlin".into()) }
    );
}

#[test]
fn lone_instance_keeps_its_recurrence_id() {
    let invite = parse_fixture("lone_instance.ics");
    assert_eq!(invite.recurrence_id.as_deref(), Some("20261216T100000"));
    assert_eq!(invite.summary, "1:1 (moved)");
    assert_eq!(invite.repeat, None);
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 12, 16, 13, 0), tzid: Some("Europe/Berlin".into()) }
    );
}

#[test]
fn several_exceptions_take_the_first() {
    let ics = b"BEGIN:VCALENDAR\nMETHOD:REQUEST\n\
        BEGIN:VEVENT\nUID:r\nRECURRENCE-ID:20260101T100000Z\nDTSTART:20260101T110000Z\nSUMMARY:one\nEND:VEVENT\n\
        BEGIN:VEVENT\nUID:r\nRECURRENCE-ID:20260108T100000Z\nDTSTART:20260108T110000Z\nSUMMARY:two\nEND:VEVENT\n\
        END:VCALENDAR\n";
    let invite = parse_invite(ics).expect("parses");
    assert_eq!(invite.summary, "one");
    assert_eq!(invite.recurrence_id.as_deref(), Some("20260101T100000Z"));
}

#[test]
fn missing_summary_is_empty() {
    let invite = parse_invite(&event("DTSTART:20260410T083000Z")).expect("parses");
    assert_eq!(invite.summary, "");
    assert_eq!(invite.location, None);
}

#[test]
fn unknown_properties_and_components_are_ignored() {
    let invite = parse_invite(&event(
        "DTSTART:20260410T083000Z\nX-WR-ANYTHING;X-P=\"a;b:c\":value\nBEGIN:X-THING\nSUMMARY:not this\nEND:X-THING\n\
         SUMMARY:this",
    ))
    .expect("parses");
    assert_eq!(invite.summary, "this");
}

#[test]
fn bad_attendees_are_skipped_and_duplicates_dropped() {
    let invite = parse_invite(&event(
        "DTSTART:20260410T083000Z\n\
         ATTENDEE;CN=No address:mailto:\n\
         ATTENDEE;CN=Not mail:urn:uuid:1234\n\
         ATTENDEE;CN=\"Unterminated:mailto:x@example.com\n\
         ATTENDEE;CN=Fine:MailTo:Fine@Example.COM\n\
         ATTENDEE;CN=Again:mailto:fine@example.com",
    ))
    .expect("parses");
    assert_eq!(invite.attendees.len(), 1);
    assert_eq!(invite.attendees[0].person, Person { email: "fine@example.com".into(), name: Some("Fine".into()) });
}

#[test]
fn attendees_are_capped() {
    let mut props = String::from("DTSTART:20260410T083000Z");
    for n in 0..600 {
        props.push_str(&format!("\nATTENDEE:mailto:person{n}@example.com"));
    }
    let invite = parse_invite(&event(&props)).expect("parses");
    assert_eq!(invite.attendees.len(), rimu_calendar::MAX_ATTENDEES);
    assert_eq!(invite.attendees[499].person.email, "person499@example.com");
}

#[test]
fn caret_encoded_parameter_values() {
    let invite =
        parse_invite(&event("DTSTART:20260410T083000Z\nORGANIZER;CN=\"Anna ^'Nan^' O^^Neil\":mailto:anna@example.com"))
            .expect("parses");
    assert_eq!(invite.organizer.and_then(|p| p.name).as_deref(), Some("Anna \"Nan\" O^Neil"));
}

#[test]
fn folded_line_splitting_a_multibyte_character() {
    // Outlook folds at 75 octets, which can fall inside a UTF-8 sequence.
    let mut ics = b"BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\nDTSTART:20260410T083000Z\r\nSUMMARY:Caf".to_vec();
    ics.extend_from_slice(&[0xC3, b'\r', b'\n', b' ', 0xA9]);
    ics.extend_from_slice(b" au lait\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
    assert_eq!(parse_invite(&ics).expect("parses").summary, "Café au lait");
}

#[test]
fn tab_folding_and_bare_line_feeds() {
    let ics = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:u\nDTSTART:20260410T083000Z\nSUMMARY:Long\n\t title\nEND:VEVENT\nEND:VCALENDAR";
    assert_eq!(parse_invite(ics).expect("parses").summary, "Long title");
}

#[test]
fn lower_case_names_and_byte_order_mark() {
    let mut ics = vec![0xEF, 0xBB, 0xBF];
    ics.extend_from_slice(
        b"begin:vcalendar\nmethod:request\nbegin:vevent\nuid:u\ndtstart;tzid=Europe/Berlin:20260110T100000\nsummary:x\nend:vevent\nend:vcalendar\n",
    );
    let invite = parse_invite(&ics).expect("parses");
    assert_eq!(invite.method, Method::Request);
    assert_eq!(
        invite.start,
        EventTime::Instant { utc_seconds: utc(2026, 1, 10, 9, 0), tzid: Some("Europe/Berlin".into()) }
    );
}

#[test]
fn malformed_inputs_are_errors() {
    assert_eq!(parse_invite(b""), Err(InviteError::NotCalendar));
    assert_eq!(parse_invite(b"\x00\xff\xfe garbage \x01"), Err(InviteError::NotCalendar));
    assert_eq!(parse_invite(b"BEGIN:VCALENDAR\nVERSION:2.0\nEND:VCALENDAR\n"), Err(InviteError::NoEvent));
    assert_eq!(
        parse_invite(b"BEGIN:VCALENDAR\nBEGIN:VTODO\nUID:t\nEND:VTODO\nEND:VCALENDAR\n"),
        Err(InviteError::NoEvent)
    );
    assert_eq!(parse_invite(&calendar_without_uid()), Err(InviteError::NoUid));
    assert_eq!(parse_invite(&event("UID:   \nDTSTART:20260410T083000Z")), Err(InviteError::NoUid));
    assert_eq!(parse_invite(&event("SUMMARY:no start")), Err(InviteError::BadStart));
    assert_eq!(parse_invite(&event("DTSTART:tomorrow")), Err(InviteError::BadStart));
    assert_eq!(parse_invite(&event("DTSTART:20261340T100000Z")), Err(InviteError::BadStart));
    assert_eq!(parse_invite(&event("DTSTART:20260410T250000Z")), Err(InviteError::BadStart));
    assert_eq!(parse_invite(&event("DTSTART;VALUE=DATE:20260230")), Err(InviteError::BadStart));
}

#[test]
fn unterminated_components_still_parse() {
    let ics = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:u\nDTSTART:20260410T083000Z\nSUMMARY:cut off";
    assert_eq!(parse_invite(ics).expect("parses").summary, "cut off");
}

#[test]
fn oversize_input_is_refused() {
    let mut props = String::from("DTSTART:20260410T083000Z\nDESCRIPTION:");
    props.push_str(&"x".repeat(rimu_calendar::MAX_INVITE_BYTES));
    assert_eq!(parse_invite(&event(&props)), Err(InviteError::TooLarge));
}

/// A calendar whose only event has no UID.
fn calendar_without_uid() -> Vec<u8> {
    b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:20260410T083000Z\nEND:VEVENT\nEND:VCALENDAR\n".to_vec()
}

/// The answer goes to the organizer as written, and `Rémi@` is no spelling of `rémi@`.
#[test]
fn addresses_outside_ascii_are_kept_as_written() {
    let ics = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:u\nDTSTART:20260410T083000Z\nORGANIZER:mailto:Élodie@Example.test\n\
               ATTENDEE:mailto:Rémi@example.test\nATTENDEE:mailto:rémi@example.test\nATTENDEE:MAILTO:Pat@example.test\n\
               ATTENDEE:mailto:pat@example.test\nEND:VEVENT\nEND:VCALENDAR";
    let invite = parse_invite(ics.as_bytes()).expect("parses");
    assert_eq!(invite.organizer.as_ref().unwrap().email, "Élodie@example.test");
    let invited: Vec<&str> = invite.attendees.iter().map(|attendee| attendee.person.email.as_str()).collect();
    assert_eq!(invited, ["Rémi@example.test", "rémi@example.test", "pat@example.test"]);
    let me = attendee_match(&invite, &["rémi@EXAMPLE.test"]).expect("invited");
    assert_eq!(me.person.email, "rémi@example.test");
}
