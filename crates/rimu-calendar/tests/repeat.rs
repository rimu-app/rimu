//! Recurrence rules as one English phrase, or `Complex`.

mod common;

use common::event;
use rimu_calendar::{parse_invite, Repeat};

/// The repeat of an event that starts Monday 14 December 2026, 10:00 in
/// Berlin, with the given `RRULE` value.
fn repeat(rule: &str) -> Option<Repeat> {
    let ics = event(&format!("DTSTART;TZID=Europe/Berlin:20261214T100000\nRRULE:{rule}"));
    parse_invite(&ics).expect("parses").repeat
}

/// Assert that `rule` reads as `phrase`.
fn says(rule: &str, phrase: &str) {
    assert_eq!(repeat(rule), Some(Repeat::Phrase(phrase.to_string())), "{rule}");
}

#[test]
fn daily() {
    says("FREQ=DAILY", "Repeats daily");
    says("FREQ=DAILY;INTERVAL=1", "Repeats daily");
    says("FREQ=DAILY;INTERVAL=2", "Repeats every 2 days");
}

#[test]
fn weekly() {
    says("FREQ=WEEKLY;BYDAY=MO", "Repeats weekly on Monday");
    says("FREQ=WEEKLY;BYDAY=MO,WE", "Repeats weekly on Monday and Wednesday");
    says("FREQ=WEEKLY;BYDAY=FR,MO,WE", "Repeats weekly on Monday, Wednesday and Friday");
    says("FREQ=WEEKLY;INTERVAL=2;BYDAY=TU", "Repeats every 2 weeks on Tuesday");
    says("FREQ=WEEKLY;BYDAY=SU;WKST=MO", "Repeats weekly on Sunday");
}

#[test]
fn weekly_without_days_uses_the_start_day() {
    says("FREQ=WEEKLY", "Repeats weekly on Monday");
    says("FREQ=WEEKLY;INTERVAL=3", "Repeats every 3 weeks on Monday");
}

#[test]
fn weekly_without_days_in_utc_uses_the_utc_day() {
    // 23:30 UTC on Sunday 13 December is Monday in Berlin, but the rule is
    // read in the start's own zone (UTC).
    let ics = event("DTSTART:20261213T233000Z\nRRULE:FREQ=WEEKLY");
    let invite = parse_invite(&ics).expect("parses");
    assert_eq!(invite.repeat, Some(Repeat::Phrase("Repeats weekly on Sunday".into())));
}

#[test]
fn every_weekday() {
    says("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "Repeats every weekday");
    says("FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR", "Repeats every weekday");
    says(
        "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TU,WE,TH,FR",
        "Repeats every 2 weeks on Monday, Tuesday, Wednesday, Thursday and Friday",
    );
}

#[test]
fn monthly() {
    says("FREQ=MONTHLY", "Repeats monthly");
    says("FREQ=MONTHLY;INTERVAL=3", "Repeats every 3 months");
    says("FREQ=MONTHLY;BYMONTHDAY=15", "Repeats monthly on the 15th");
    says("FREQ=MONTHLY;BYMONTHDAY=1", "Repeats monthly on the 1st");
    says("FREQ=MONTHLY;BYMONTHDAY=2", "Repeats monthly on the 2nd");
    says("FREQ=MONTHLY;BYMONTHDAY=3", "Repeats monthly on the 3rd");
    says("FREQ=MONTHLY;BYMONTHDAY=11", "Repeats monthly on the 11th");
    says("FREQ=MONTHLY;BYMONTHDAY=12", "Repeats monthly on the 12th");
    says("FREQ=MONTHLY;BYMONTHDAY=13", "Repeats monthly on the 13th");
    says("FREQ=MONTHLY;BYMONTHDAY=21", "Repeats monthly on the 21st");
    says("FREQ=MONTHLY;BYMONTHDAY=22", "Repeats monthly on the 22nd");
    says("FREQ=MONTHLY;BYMONTHDAY=23", "Repeats monthly on the 23rd");
    says("FREQ=MONTHLY;BYMONTHDAY=31", "Repeats monthly on the 31st");
    says("FREQ=MONTHLY;BYMONTHDAY=-1", "Repeats monthly on the last day");
    says("FREQ=MONTHLY;INTERVAL=2;BYMONTHDAY=15", "Repeats every 2 months on the 15th");
}

#[test]
fn monthly_on_a_weekday() {
    says("FREQ=MONTHLY;BYDAY=1MO", "Repeats monthly on the first Monday");
    says("FREQ=MONTHLY;BYDAY=+2TU", "Repeats monthly on the second Tuesday");
    says("FREQ=MONTHLY;BYDAY=3WE", "Repeats monthly on the third Wednesday");
    says("FREQ=MONTHLY;BYDAY=4TH", "Repeats monthly on the fourth Thursday");
    says("FREQ=MONTHLY;BYDAY=5SA", "Repeats monthly on the fifth Saturday");
    says("FREQ=MONTHLY;BYDAY=-1FR", "Repeats monthly on the last Friday");
}

#[test]
fn yearly() {
    says("FREQ=YEARLY", "Repeats yearly");
    says("FREQ=YEARLY;INTERVAL=4", "Repeats every 4 years");
}

#[test]
fn until_and_count() {
    // UNTIL in UTC is shown as the date in the event's zone.
    says("FREQ=WEEKLY;BYDAY=MO;UNTIL=20261231T225959Z", "Repeats weekly on Monday, until 31 Dec 2026");
    says("FREQ=DAILY;UNTIL=20270105", "Repeats daily, until 5 Jan 2027");
    says("FREQ=DAILY;UNTIL=20270105T100000", "Repeats daily, until 5 Jan 2027");
    says("FREQ=MONTHLY;BYDAY=1MO;COUNT=10", "Repeats monthly on the first Monday, 10 times");
    says("FREQ=DAILY;COUNT=1", "Repeats daily, 1 time");
    says("FREQ=WEEKLY;COUNT=2", "Repeats weekly on Monday, 2 times");
}

#[test]
fn complex_rules() {
    for rule in [
        "FREQ=HOURLY",
        "FREQ=MINUTELY;INTERVAL=15",
        "FREQ=SECONDLY",
        "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
        "FREQ=MONTHLY;BYMONTHDAY=1,15",
        "FREQ=MONTHLY;BYDAY=1MO,3MO",
        "FREQ=MONTHLY;BYDAY=MO",
        "FREQ=MONTHLY;BYDAY=-2FR",
        "FREQ=MONTHLY;BYDAY=1MO;BYMONTHDAY=7",
        "FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU",
        "FREQ=YEARLY;BYWEEKNO=20",
        "FREQ=WEEKLY;BYDAY=1MO",
        "FREQ=WEEKLY;BYMONTH=6",
        "FREQ=DAILY;BYHOUR=9,17",
        "FREQ=DAILY;BYDAY=MO,WE",
        "FREQ=DAILY;COUNT=3;UNTIL=20270101T000000Z",
        "FREQ=DAILY;X-NAME=1",
        "FREQ=DAILY;INTERVAL=0",
        "FREQ=DAILY;UNTIL=soon",
        "FREQ=DAILY;COUNT=lots",
        "INTERVAL=2",
        "FREQ=FORTNIGHTLY",
        "RSCALE=CHINESE;FREQ=YEARLY",
        "garbage",
    ] {
        assert_eq!(repeat(rule), Some(Repeat::Complex), "{rule}");
    }
}

#[test]
fn several_rules_are_complex() {
    let ics = event("DTSTART:20261214T100000Z\nRRULE:FREQ=DAILY\nRRULE:FREQ=WEEKLY");
    assert_eq!(parse_invite(&ics).expect("parses").repeat, Some(Repeat::Complex));
}

#[test]
fn no_rule_no_repeat() {
    let ics = event("DTSTART:20261214T100000Z\nRDATE:20261215T100000Z");
    assert_eq!(parse_invite(&ics).expect("parses").repeat, None);
}

#[test]
fn all_day_weekly() {
    let ics = event("DTSTART;VALUE=DATE:20261218\nRRULE:FREQ=WEEKLY");
    assert_eq!(parse_invite(&ics).expect("parses").repeat, Some(Repeat::Phrase("Repeats weekly on Friday".into())));
}
