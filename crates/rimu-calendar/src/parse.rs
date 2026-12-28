//! Reading an invitation into the public [`Invite`] model.

use std::collections::HashSet;

use chrono::{Datelike, TimeDelta};

use crate::error::InviteError;
use crate::lines::{parse_document, Component, Property};
use crate::model::{Attendee, EventTime, Invite, Method, PartStat, Person, Repeat};
use crate::repeat::describe;
use crate::rrule::parse_rrule;
use crate::text::{clean, clean_value, is_invisible_format, unescape};
use crate::time::{all_day, parse_date_value, parse_duration, DateValue, Moment};
use crate::{MAX_ATTENDEES, MAX_INVITE_BYTES, MAX_LOCATION_CHARS, MAX_NAME_CHARS, MAX_SUMMARY_CHARS};

/// Longest address accepted, in bytes (RFC 5321's path limit).
const MAX_ADDRESS_BYTES: usize = 254;

/// Read the iCalendar part of an invitation.
///
/// `ics` is the raw `text/calendar` content (UTF-8, CRLF or LF line ends).
/// The event shown is the first `VEVENT` without `RECURRENCE-ID` (the
/// master), or the first `VEVENT` when all have one. Returns the event, or
/// an error when the input is over [`MAX_INVITE_BYTES`], holds no
/// `VCALENDAR` or no `VEVENT`, or the event has no `UID` or no readable
/// `DTSTART`. Everything else is read leniently: unknown properties are
/// ignored, unreadable attendees skipped, a missing `SUMMARY` is empty.
pub fn parse_invite(ics: &[u8]) -> Result<Invite, InviteError> {
    let calendar = read_calendar(ics)?;
    let event = select_event(&calendar)?;
    invite_from(&calendar, event)
}

/// Read the first `VCALENDAR` of the input.
///
/// Returns it, or [`InviteError::TooLarge`] / [`InviteError::NotCalendar`].
pub(crate) fn read_calendar(ics: &[u8]) -> Result<Component, InviteError> {
    if ics.len() > MAX_INVITE_BYTES {
        return Err(InviteError::TooLarge);
    }
    parse_document(ics).into_iter().find(|component| component.name == "VCALENDAR").ok_or(InviteError::NotCalendar)
}

/// Choose the event an invitation is about: the first `VEVENT` without
/// `RECURRENCE-ID`, else the first `VEVENT`.
///
/// Returns it, or [`InviteError::NoEvent`].
pub(crate) fn select_event(calendar: &Component) -> Result<&Component, InviteError> {
    calendar
        .children_named("VEVENT")
        .find(|event| event.property("RECURRENCE-ID").is_none())
        .or_else(|| calendar.children_named("VEVENT").next())
        .ok_or(InviteError::NoEvent)
}

/// Build the public model of `event`, a `VEVENT` of `calendar`.
///
/// Returns the invite, or [`InviteError::NoUid`] / [`InviteError::BadStart`].
pub(crate) fn invite_from(calendar: &Component, event: &Component) -> Result<Invite, InviteError> {
    let uid = event
        .property("UID")
        .map(|property| property.value.trim())
        .filter(|uid| !uid.is_empty())
        .ok_or(InviteError::NoUid)?
        .to_string();
    let start_moment =
        event.property("DTSTART").and_then(|property| Moment::read(property, calendar)).ok_or(InviteError::BadStart)?;
    let start = start_moment.to_event_time();
    let end = read_end(calendar, event, &start_moment, &start);
    let method = Method::from_value(calendar.property("METHOD").map(|property| property.value.as_str()));
    let status_cancelled =
        event.property("STATUS").is_some_and(|property| property.value.trim().eq_ignore_ascii_case("CANCELLED"));
    let cancelled = match method {
        Method::Cancel => true,
        Method::Request | Method::Reply | Method::Publish | Method::Counter | Method::Other => status_cancelled,
    };
    Ok(Invite {
        method,
        uid,
        sequence: event.property("SEQUENCE").and_then(|property| property.value.trim().parse().ok()).unwrap_or(0),
        recurrence_id: event.property("RECURRENCE-ID").map(|property| property.value.trim().to_string()),
        summary: event
            .property("SUMMARY")
            .and_then(|property| clean_value(&property.value, MAX_SUMMARY_CHARS))
            .unwrap_or_default(),
        location: event.property("LOCATION").and_then(|property| clean_value(&property.value, MAX_LOCATION_CHARS)),
        start,
        end,
        repeat: read_repeat(event, &start_moment),
        organizer: event.property("ORGANIZER").and_then(read_person),
        attendees: read_attendees(event),
        cancelled,
        dtstamp_utc_seconds: event.property("DTSTAMP").and_then(|property| match parse_date_value(&property.value)? {
            DateValue::Utc(at) | DateValue::Local(at) => Some(at.and_utc().timestamp()),
            DateValue::Date(_) => None,
        }),
    })
}

/// The end of an event.
///
/// For an all-day start: the last day covered (`DTEND` minus one day, the
/// `DURATION` in whole days minus one, or the start day itself), never
/// before the start. For a timed start: `DTEND`, or the start plus
/// `DURATION`; `None` when neither is readable, when `DTEND` is a date, or
/// when the end comes before the start.
fn read_end(calendar: &Component, event: &Component, start: &Moment, start_time: &EventTime) -> Option<EventTime> {
    let dtend = event.property("DTEND").and_then(|property| Moment::read(property, calendar));
    let duration = event.property("DURATION").and_then(|property| parse_duration(&property.value));
    match start {
        Moment::Date(first) => {
            let last = match (dtend, duration) {
                (Some(Moment::Date(exclusive)), _) => exclusive.pred_opt(),
                (Some(Moment::Timed { .. }), _) => None,
                (None, Some(duration)) if !duration.negative && duration.days > 0 => {
                    first.checked_add_signed(TimeDelta::try_days(duration.days - 1)?)
                }
                (None, Some(_) | None) => None,
            };
            Some(all_day(last.filter(|last| last >= first).unwrap_or(*first)))
        }
        Moment::Timed { .. } => {
            let end = match (dtend, duration) {
                (Some(end @ Moment::Timed { .. }), _) => Some(end.to_event_time()),
                (Some(Moment::Date(_)), _) => None,
                (None, Some(duration)) => start.timed_end_after(&duration),
                (None, None) => None,
            }?;
            (!ends_before(&end, start_time)).then_some(end)
        }
    }
}

/// Whether `end` is earlier than `start` (both of the same kind; times of
/// different kinds are never compared).
fn ends_before(end: &EventTime, start: &EventTime) -> bool {
    match (end, start) {
        (EventTime::Instant { utc_seconds: end, .. }, EventTime::Instant { utc_seconds: start, .. }) => end < start,
        (
            EventTime::Floating { year, month, day, hour, minute },
            EventTime::Floating { year: y, month: mo, day: d, hour: h, minute: mi },
        ) => (year, month, day, hour, minute) < (y, mo, d, h, mi),
        (EventTime::AllDay { year, month, day }, EventTime::AllDay { year: y, month: m, day: d }) => {
            (year, month, day) < (y, m, d)
        }
        // Times of different kinds are not compared.
        (EventTime::Instant { .. }, EventTime::Floating { .. } | EventTime::AllDay { .. })
        | (EventTime::Floating { .. }, EventTime::Instant { .. } | EventTime::AllDay { .. })
        | (EventTime::AllDay { .. }, EventTime::Instant { .. } | EventTime::Floating { .. }) => false,
    }
}

/// How the event repeats: `None` without `RRULE`, [`Repeat::Complex`] for
/// several rules or one without a phrase.
fn read_repeat(event: &Component, start: &Moment) -> Option<Repeat> {
    let mut rules = event.properties_named("RRULE");
    let first = rules.next()?;
    if rules.next().is_some() {
        return Some(Repeat::Complex);
    }
    let Some(rule) = parse_rrule(&first.value) else {
        return Some(Repeat::Complex);
    };
    let until = rule.until.as_deref().and_then(parse_date_value).map(|until| match until {
        DateValue::Date(date) => date,
        DateValue::Local(local) => local.date(),
        DateValue::Utc(at) => {
            let local = start.zone().and_then(|zone| zone.utc_to_local(at.and_utc().timestamp()));
            local.map_or(at.date(), |local| local.date())
        }
    });
    Some(describe(&rule, start.local_date().weekday(), until))
}

/// The attendees, in file order, without unreadable ones or duplicates,
/// at most [`MAX_ATTENDEES`].
fn read_attendees(event: &Component) -> Vec<Attendee> {
    let mut seen = HashSet::new();
    let mut attendees = Vec::new();
    for property in event.properties_named("ATTENDEE") {
        let Some(person) = read_person(property) else {
            continue;
        };
        if !seen.insert(rimu_model::mailbox_key(&person.email)) {
            continue;
        }
        attendees.push(Attendee {
            person,
            partstat: PartStat::from_param(property.param("PARTSTAT")),
            role_optional: property.param("ROLE").is_some_and(|role| role.eq_ignore_ascii_case("OPT-PARTICIPANT")),
            rsvp: property.param("RSVP").is_some_and(|rsvp| rsvp.eq_ignore_ascii_case("TRUE")),
        });
        if attendees.len() == MAX_ATTENDEES {
            break;
        }
    }
    attendees
}

/// Read an `ORGANIZER` or `ATTENDEE` line.
///
/// The address is the value without `mailto:` (any case), or the `EMAIL`
/// parameter when the value is not an address (Apple writes `urn:uuid:`
/// values with one). The name is `CN`, unescaped and cleaned. Returns
/// `None` when no usable address is found.
fn read_person(property: &Property) -> Option<Person> {
    let email = address(&property.value).or_else(|| property.param("EMAIL").and_then(address))?;
    let name = property.param("CN").map(|name| clean(&unescape(name), MAX_NAME_CHARS)).filter(|name| !name.is_empty());
    Some(Person { email, name })
}

/// The address (`rimu_model::mailbox_as_kept`) of a `mailto:` value (or a bare address).
///
/// Returns `None` unless the result has exactly one `@` with text on both
/// sides, is at most [`MAX_ADDRESS_BYTES`] long, and holds no white space,
/// control or invisible formatting characters, nor any of `<>"(),;:[]\`.
fn address(value: &str) -> Option<String> {
    let value = value.trim();
    let value = match value.get(..7) {
        Some(scheme) if scheme.eq_ignore_ascii_case("mailto:") => &value[7..],
        // Deliberate: any other value is tried as a bare address.
        _ => value,
    };
    valid_address(value).then(|| rimu_model::mailbox_as_kept(value))
}

/// Whether `value` is usable as an attendee address (see [`address`]).
pub(crate) fn valid_address(value: &str) -> bool {
    let Some((local, domain)) = value.split_once('@') else {
        return false;
    };
    !local.is_empty()
        && !domain.is_empty()
        && !domain.contains('@')
        && value.len() <= MAX_ADDRESS_BYTES
        && !value.chars().any(|c| {
            c.is_whitespace()
                || c.is_control()
                || is_invisible_format(c)
                || matches!(c, '\u{200C}' | '\u{200D}')
                || "<>\"(),;:[]\\".contains(c)
        })
}
