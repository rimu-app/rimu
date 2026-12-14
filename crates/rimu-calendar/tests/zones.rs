//! Time zones: IANA names, Windows names, the file's own VTIMEZONE, and the
//! fallback to floating time.

mod common;

use common::{calendar, event, utc};
use rimu_calendar::{parse_invite, windows_zone_to_iana, EventTime};

/// The start of an event with the given `DTSTART` line (and calendar-level
/// `extra` lines).
fn start(extra: &str, dtstart: &str) -> EventTime {
    parse_invite(&calendar(extra, dtstart)).expect("parses").start
}

/// An `Instant` with an IANA zone name.
fn instant(utc_seconds: i64, tzid: &str) -> EventTime {
    EventTime::Instant { utc_seconds, tzid: Some(tzid.to_string()) }
}

#[test]
fn berlin_summer_and_winter_have_different_offsets() {
    assert_eq!(
        start("", "DTSTART;TZID=Europe/Berlin:20260715T100000"),
        instant(utc(2026, 7, 15, 8, 0), "Europe/Berlin")
    );
    assert_eq!(
        start("", "DTSTART;TZID=Europe/Berlin:20260115T100000"),
        instant(utc(2026, 1, 15, 9, 0), "Europe/Berlin")
    );
}

#[test]
fn quoted_tzid() {
    assert_eq!(
        start("", "DTSTART;TZID=\"Europe/Berlin\":20260115T100000"),
        instant(utc(2026, 1, 15, 9, 0), "Europe/Berlin")
    );
}

#[test]
fn local_time_in_the_spring_gap_uses_the_offset_before_it() {
    // 29 March 2026 02:30 does not exist in Berlin; read with +01:00.
    assert_eq!(
        start("", "DTSTART;TZID=Europe/Berlin:20260329T023000"),
        instant(utc(2026, 3, 29, 1, 30), "Europe/Berlin")
    );
}

#[test]
fn local_time_in_the_autumn_overlap_takes_the_earlier_instant() {
    // 25 October 2026 02:30 happens twice in Berlin; the first is +02:00.
    assert_eq!(
        start("", "DTSTART;TZID=Europe/Berlin:20261025T023000"),
        instant(utc(2026, 10, 25, 0, 30), "Europe/Berlin")
    );
}

#[test]
fn windows_zone_names_without_vtimezone() {
    let cases = [
        ("Pacific Standard Time", "America/Los_Angeles", utc(2026, 7, 1, 16, 0)),
        ("W. Europe Standard Time", "Europe/Berlin", utc(2026, 7, 1, 7, 0)),
        ("Singapore Standard Time", "Asia/Singapore", utc(2026, 7, 1, 1, 0)),
        ("GMT Standard Time", "Europe/London", utc(2026, 7, 1, 8, 0)),
        ("India Standard Time", "Asia/Kolkata", utc(2026, 7, 1, 3, 30)),
        ("tokyo standard time", "Asia/Tokyo", utc(2026, 7, 1, 0, 0)),
        ("UTC-08", "Etc/GMT+8", utc(2026, 7, 1, 17, 0)),
    ];
    for (windows, iana, expected) in cases {
        let line = format!("DTSTART;TZID={windows}:20260701T090000");
        assert_eq!(start("", &line), instant(expected, iana), "{windows}");
    }
}

#[test]
fn every_windows_zone_maps_to_a_known_iana_zone() {
    let names = rimu_calendar::windows_zone_names();
    assert!(names.len() >= 60, "only {} Windows zones", names.len());
    for name in names {
        let iana = windows_zone_to_iana(name).unwrap_or_else(|| panic!("{name} unmapped"));
        assert!(iana.parse::<chrono_tz::Tz>().is_ok(), "{name} -> {iana} is not in chrono-tz");
    }
    assert_eq!(windows_zone_to_iana("Not A Zone"), None);
}

#[test]
fn prefixed_iana_names() {
    for tzid in [
        "/freeassociation.sourceforge.net/Tzfile/Europe/Berlin",
        "/freeassociation.sourceforge.net/Europe/Berlin",
        "/mozilla.org/20050126_1/Europe/Berlin",
        "/citadel.org/20190914_1/Europe/Berlin",
    ] {
        let line = format!("DTSTART;TZID={tzid}:20260115T100000");
        assert_eq!(start("", &line), instant(utc(2026, 1, 15, 9, 0), "Europe/Berlin"), "{tzid}");
    }
}

/// An Outlook-style custom zone, +01:00 in winter and +02:00 from the last
/// Sunday of March to the last Sunday of October.
const CUSTOM_ZONE: &str = "BEGIN:VTIMEZONE\nTZID:Customized Time Zone\nBEGIN:STANDARD\nDTSTART:16010101T030000\n\
    TZOFFSETFROM:+0200\nTZOFFSETTO:+0100\nRRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10\nEND:STANDARD\n\
    BEGIN:DAYLIGHT\nDTSTART:16010101T020000\nTZOFFSETFROM:+0100\nTZOFFSETTO:+0200\n\
    RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3\nEND:DAYLIGHT\nEND:VTIMEZONE\n";

#[test]
fn custom_tzid_resolved_from_its_vtimezone() {
    let summer = start(CUSTOM_ZONE, "DTSTART;TZID=Customized Time Zone:20260715T100000");
    assert_eq!(summer, EventTime::Instant { utc_seconds: utc(2026, 7, 15, 8, 0), tzid: None });
    let winter = start(CUSTOM_ZONE, "DTSTART;TZID=Customized Time Zone:20261215T100000");
    assert_eq!(winter, EventTime::Instant { utc_seconds: utc(2026, 12, 15, 9, 0), tzid: None });
    // The day of the change: 02:30 on 29 March is in the gap, read with +01:00.
    let gap = start(CUSTOM_ZONE, "DTSTART;TZID=Customized Time Zone:20260329T023000");
    assert_eq!(gap, EventTime::Instant { utc_seconds: utc(2026, 3, 29, 1, 30), tzid: None });
    // 02:30 on 25 October happens twice; the first is +02:00.
    let overlap = start(CUSTOM_ZONE, "DTSTART;TZID=Customized Time Zone:20261025T023000");
    assert_eq!(overlap, EventTime::Instant { utc_seconds: utc(2026, 10, 25, 0, 30), tzid: None });
}

#[test]
fn outlook_display_name_tzid_uses_its_vtimezone() {
    let tzid = "(UTC+01:00) Amsterdam, Berlin, Bern, Rome, Stockholm, Vienna";
    let zone = CUSTOM_ZONE.replace("Customized Time Zone", tzid);
    let line = format!("DTSTART;TZID=\"{tzid}\":20260715T100000");
    assert_eq!(start(&zone, &line), EventTime::Instant { utc_seconds: utc(2026, 7, 15, 8, 0), tzid: None });
}

#[test]
fn single_observance_vtimezone() {
    let zone = "BEGIN:VTIMEZONE\nTZID:India\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0530\n\
        TZOFFSETTO:+0530\nEND:STANDARD\nEND:VTIMEZONE\n";
    assert_eq!(
        start(zone, "DTSTART;TZID=India:20260701T090000"),
        EventTime::Instant { utc_seconds: utc(2026, 7, 1, 3, 30), tzid: None }
    );
}

#[test]
fn vtimezone_with_dated_changes() {
    // A zone that moved from +03:00 to +04:00 in 2020, written as two
    // observances without rules.
    let zone = "BEGIN:VTIMEZONE\nTZID:Shifted\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0300\n\
        TZOFFSETTO:+0300\nEND:STANDARD\nBEGIN:STANDARD\nDTSTART:20200301T000000\nTZOFFSETFROM:+0300\n\
        TZOFFSETTO:+0400\nEND:STANDARD\nEND:VTIMEZONE\n";
    assert_eq!(
        start(zone, "DTSTART;TZID=Shifted:20190701T090000"),
        EventTime::Instant { utc_seconds: utc(2019, 7, 1, 6, 0), tzid: None }
    );
    assert_eq!(
        start(zone, "DTSTART;TZID=Shifted:20260701T090000"),
        EventTime::Instant { utc_seconds: utc(2026, 7, 1, 5, 0), tzid: None }
    );
}

#[test]
fn vtimezone_with_rdates_and_until() {
    // Daylight time ended for good in 2022 (UNTIL), then a fixed offset.
    let zone = "BEGIN:VTIMEZONE\nTZID:Ended\n\
        BEGIN:DAYLIGHT\nDTSTART:20000326T020000\nTZOFFSETFROM:+0100\nTZOFFSETTO:+0200\n\
        RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU;UNTIL=20220327T010000Z\nEND:DAYLIGHT\n\
        BEGIN:STANDARD\nDTSTART:20001029T030000\nTZOFFSETFROM:+0200\nTZOFFSETTO:+0100\n\
        RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20211031T010000Z\nEND:STANDARD\n\
        BEGIN:STANDARD\nDTSTART:20220327T020000\nTZOFFSETFROM:+0100\nTZOFFSETTO:+0200\nRDATE:20220327T020000\n\
        END:STANDARD\nEND:VTIMEZONE\n";
    assert_eq!(
        start(zone, "DTSTART;TZID=Ended:20211201T100000"),
        EventTime::Instant { utc_seconds: utc(2021, 12, 1, 9, 0), tzid: None }
    );
    assert_eq!(
        start(zone, "DTSTART;TZID=Ended:20261201T100000"),
        EventTime::Instant { utc_seconds: utc(2026, 12, 1, 8, 0), tzid: None }
    );
}

#[test]
fn vtimezone_with_old_style_month_day_rule() {
    // US rules as some exporters still write them: the second Sunday of
    // March as BYDAY=SU with BYMONTHDAY=8..14.
    let zone = "BEGIN:VTIMEZONE\nTZID:US Eastern\n\
        BEGIN:DAYLIGHT\nDTSTART:20070311T020000\nTZOFFSETFROM:-0500\nTZOFFSETTO:-0400\n\
        RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=SU;BYMONTHDAY=8,9,10,11,12,13,14\nEND:DAYLIGHT\n\
        BEGIN:STANDARD\nDTSTART:20071104T020000\nTZOFFSETFROM:-0400\nTZOFFSETTO:-0500\n\
        RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=SU;BYMONTHDAY=1,2,3,4,5,6,7\nEND:STANDARD\nEND:VTIMEZONE\n";
    // 2026: DST from 8 March to 1 November.
    assert_eq!(
        start(zone, "DTSTART;TZID=US Eastern:20260309T090000"),
        EventTime::Instant { utc_seconds: utc(2026, 3, 9, 13, 0), tzid: None }
    );
    assert_eq!(
        start(zone, "DTSTART;TZID=US Eastern:20260307T090000"),
        EventTime::Instant { utc_seconds: utc(2026, 3, 7, 14, 0), tzid: None }
    );
}

#[test]
fn iana_name_wins_over_its_vtimezone() {
    // A VTIMEZONE that disagrees with the IANA rules is not used for an
    // IANA name: the zone database is more complete.
    let zone = "BEGIN:VTIMEZONE\nTZID:Europe/Berlin\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0100\n\
        TZOFFSETTO:+0100\nEND:STANDARD\nEND:VTIMEZONE\n";
    assert_eq!(
        start(zone, "DTSTART;TZID=Europe/Berlin:20260715T100000"),
        instant(utc(2026, 7, 15, 8, 0), "Europe/Berlin")
    );
}

#[test]
fn unreadable_vtimezone_falls_back_to_floating() {
    let zone = "BEGIN:VTIMEZONE\nTZID:Odd\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0100\n\
        TZOFFSETTO:+0100\nRRULE:FREQ=MONTHLY;BYMONTHDAY=1\nEND:STANDARD\nEND:VTIMEZONE\n";
    assert_eq!(
        start(zone, "DTSTART;TZID=Odd:20260715T100000"),
        EventTime::Floating { year: 2026, month: 7, day: 15, hour: 10, minute: 0 }
    );
}

#[test]
fn unresolvable_tzid_is_floating() {
    assert_eq!(
        start("", "DTSTART;TZID=Mars/Olympus_Mons:20260715T100000"),
        EventTime::Floating { year: 2026, month: 7, day: 15, hour: 10, minute: 0 }
    );
}

#[test]
fn utc_with_a_tzid_parameter_is_still_utc() {
    // RFC 5545 forbids the combination; the Z wins.
    assert_eq!(
        start("", "DTSTART;TZID=Europe/Berlin:20260715T100000Z"),
        EventTime::Instant { utc_seconds: utc(2026, 7, 15, 10, 0), tzid: None }
    );
}

#[test]
fn end_in_a_different_zone() {
    let invite =
        parse_invite(&event("DTSTART;TZID=Europe/Berlin:20260715T100000\nDTEND;TZID=America/New_York:20260715T060000"))
            .expect("parses");
    assert_eq!(invite.end, Some(instant(utc(2026, 7, 15, 10, 0), "America/New_York")));
}

/// Well-known rows of CLDR's windowsZones.xml ("001" territory) stay as
/// they are there, with the current IANA spelling.
#[test]
fn well_known_windows_zones_match_cldr() {
    let pinned = [
        ("Pacific Standard Time", "America/Los_Angeles"),
        ("Eastern Standard Time", "America/New_York"),
        ("GMT Standard Time", "Europe/London"),
        ("W. Europe Standard Time", "Europe/Berlin"),
        ("Romance Standard Time", "Europe/Paris"),
        ("FLE Standard Time", "Europe/Kyiv"),
        ("Russian Standard Time", "Europe/Moscow"),
        ("India Standard Time", "Asia/Kolkata"),
        ("Singapore Standard Time", "Asia/Singapore"),
        ("China Standard Time", "Asia/Shanghai"),
        ("Tokyo Standard Time", "Asia/Tokyo"),
        ("AUS Eastern Standard Time", "Australia/Sydney"),
        ("New Zealand Standard Time", "Pacific/Auckland"),
        ("Central Asia Standard Time", "Asia/Bishkek"),
        ("British Columbia Standard Time", "America/Vancouver"),
        ("Alberta Standard Time", "America/Edmonton"),
        ("Manitoba Standard Time", "America/Winnipeg"),
        ("UTC", "Etc/UTC"),
    ];
    for (windows, iana) in pinned {
        assert_eq!(windows_zone_to_iana(windows), Some(iana), "{windows}");
    }
}
