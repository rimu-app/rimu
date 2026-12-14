//! Building the iTIP `REPLY` (RFC 5546) that answers an invitation.

use chrono::DateTime;

use crate::error::InviteError;
use crate::lines::Component;
use crate::model::Answer;
use crate::parse::{invite_from, read_calendar, select_event, valid_address};
use crate::text::{clean, quote_param};
use crate::MAX_NAME_CHARS;

/// Longest physical line written, in octets, without the CRLF (RFC 5545).
const FOLD_OCTETS: usize = 75;

/// Build the `text/calendar` body that answers an invitation.
///
/// `invite_ics` is the invitation as received; the event answered is the
/// one [`crate::parse_invite`] shows. `attendee_email` is the user's address
/// as it should appear (written exactly as given); `attendee_name` an
/// optional display name (cleaned, shortened and quoted as `CN`); `answer`
/// the user's answer; `dtstamp_utc_seconds` the time of the answer.
///
/// The result is a complete `VCALENDAR` with `METHOD:REPLY`, CRLF line ends
/// and lines folded at 75 octets. Its one `VEVENT` copies `UID`,
/// `RECURRENCE-ID`, `DTSTART`, `DTEND` (or `DURATION`), `SUMMARY` and
/// `ORGANIZER` verbatim from the invitation, states `SEQUENCE`, has exactly
/// one `ATTENDEE` (the user, with `PARTSTAT`) and a new `DTSTAMP`; the
/// `VTIMEZONE`s those times name are copied verbatim too. Nothing else is
/// copied: no description, alarms or other attendees.
///
/// Returns the body, or an error when the invitation cannot be read (as for
/// `parse_invite`), the address is unusable, or a line to be copied holds
/// a control character (a bare CR, say), which could otherwise smuggle a
/// property into the reply ([`InviteError::UnsafeValue`]).
pub fn build_reply(
    invite_ics: &[u8],
    attendee_email: &str,
    attendee_name: Option<&str>,
    answer: Answer,
    dtstamp_utc_seconds: i64,
) -> Result<String, InviteError> {
    let calendar = read_calendar(invite_ics)?;
    let event = select_event(&calendar)?;
    let invite = invite_from(&calendar, event)?;
    if !valid_address(attendee_email) {
        return Err(InviteError::UnsafeValue);
    }
    let dtstamp = DateTime::from_timestamp(dtstamp_utc_seconds, 0).ok_or(InviteError::UnsafeValue)?;

    let mut lines: Vec<String> =
        ["BEGIN:VCALENDAR", "PRODID:-//Rimu//Mail//EN", "VERSION:2.0", "METHOD:REPLY"].map(String::from).to_vec();
    for zone in needed_zones(&calendar, event) {
        for line in &zone.raw {
            lines.push(checked(line)?);
        }
    }
    lines.push("BEGIN:VEVENT".to_string());
    copy(event, "UID", &mut lines)?;
    lines.push(format!("SEQUENCE:{}", invite.sequence));
    copy(event, "RECURRENCE-ID", &mut lines)?;
    copy(event, "DTSTART", &mut lines)?;
    if event.property("DTEND").is_some() {
        copy(event, "DTEND", &mut lines)?;
    } else {
        copy(event, "DURATION", &mut lines)?;
    }
    copy(event, "SUMMARY", &mut lines)?;
    copy(event, "ORGANIZER", &mut lines)?;
    let name = attendee_name.map(|name| clean(name, MAX_NAME_CHARS)).filter(|name| !name.is_empty());
    let cn = name.map(|name| format!(";CN={}", quote_param(&name))).unwrap_or_default();
    lines.push(format!("ATTENDEE;PARTSTAT={}{cn}:mailto:{attendee_email}", answer.partstat_value()));
    lines.push(format!("DTSTAMP:{}", dtstamp.format("%Y%m%dT%H%M%SZ")));
    lines.push("END:VEVENT".to_string());
    lines.push("END:VCALENDAR".to_string());

    let mut out = String::new();
    for line in &lines {
        fold_into(line, &mut out);
    }
    Ok(out)
}

/// The calendar's `VTIMEZONE`s named by the `TZID` of the event's
/// `DTSTART`, `DTEND` and `RECURRENCE-ID`, each once, in that order.
fn needed_zones<'a>(calendar: &'a Component, event: &Component) -> Vec<&'a Component> {
    let mut zones: Vec<&Component> = Vec::new();
    for name in ["DTSTART", "DTEND", "RECURRENCE-ID"] {
        let Some(tzid) = event.property(name).and_then(|property| property.param("TZID")) else {
            continue;
        };
        let found = calendar
            .children_named("VTIMEZONE")
            .find(|zone| zone.property("TZID").is_some_and(|property| property.value.trim() == tzid.trim()));
        if let Some(zone) = found {
            if !zones.iter().any(|known| std::ptr::eq(*known, zone)) {
                zones.push(zone);
            }
        }
    }
    zones
}

/// Append the first `name` line of `event` verbatim, if there is one.
///
/// Returns [`InviteError::UnsafeValue`] when the line holds a control
/// character.
fn copy(event: &Component, name: &str, lines: &mut Vec<String>) -> Result<(), InviteError> {
    if let Some(property) = event.property(name) {
        lines.push(checked(&property.raw)?);
    }
    Ok(())
}

/// A line to be copied, after checking that it holds no control character
/// other than a tab. Unfolding leaves no CRLF in a line, but a bare CR (or
/// another control character) could still be read as a line break by the
/// receiver. Returns the line, or [`InviteError::UnsafeValue`].
fn checked(line: &str) -> Result<String, InviteError> {
    if line.chars().any(|c| c.is_control() && c != '\t') {
        return Err(InviteError::UnsafeValue);
    }
    Ok(line.to_string())
}

/// Write `line` to `out` folded at [`FOLD_OCTETS`] octets (continuations
/// start with a space, which counts), never inside a UTF-8 character, each
/// physical line ended with CRLF.
fn fold_into(line: &str, out: &mut String) {
    let mut width = 0;
    for c in line.chars() {
        if width + c.len_utf8() > FOLD_OCTETS {
            out.push_str("\r\n ");
            width = 1;
        }
        out.push(c);
        width += c.len_utf8();
    }
    out.push_str("\r\n");
}
