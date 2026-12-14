//! Helpers shared by the integration tests.

#![allow(dead_code)]

use chrono::{TimeZone, Utc};

/// Read a fixture file from `tests/fixtures`.
///
/// `name` is the file name. Returns its bytes; panics when it is missing.
pub fn fixture(name: &str) -> Vec<u8> {
    let path = format!("{}/tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read(&path).unwrap_or_else(|error| panic!("{path}: {error}"))
}

/// Wrap event properties in a `METHOD:REQUEST` calendar with one `VEVENT`.
///
/// `props` are content lines separated by `\n`, without `BEGIN:VEVENT`.
/// A `UID` is added unless `props` has one. Returns the calendar's bytes.
pub fn event(props: &str) -> Vec<u8> {
    calendar("", props)
}

/// Like [`event`], with `extra` calendar-level lines (such as a
/// `VTIMEZONE`) placed before the `VEVENT`.
pub fn calendar(extra: &str, props: &str) -> Vec<u8> {
    let uid = if props.lines().any(|line| line.starts_with("UID")) { "" } else { "UID:test-uid@example.com\n" };
    format!(
        "BEGIN:VCALENDAR\nVERSION:2.0\nPRODID:-//Test//EN\nMETHOD:REQUEST\n{extra}BEGIN:VEVENT\n{uid}{props}\nEND:VEVENT\nEND:VCALENDAR\n"
    )
    .into_bytes()
}

/// Seconds since the epoch of a UTC wall-clock time.
pub fn utc(year: i32, month: u32, day: u32, hour: u32, minute: u32) -> i64 {
    Utc.with_ymd_and_hms(year, month, day, hour, minute, 0).single().expect("valid time").timestamp()
}
