//! Reading Shide's tracker list format (version 1).
//!
//! The format is line based so that a change to the list is a readable
//! diff, and simple enough to parse without a general-purpose parser:
//!
//! ```text
//! # comment
//! shide-tracker-list 1
//! revision 2026120100
//! updated 2026-12-01
//!
//! vendor Mailchimp
//! match list-manage.com/track/open
//! match mandrillapp.com/track/open contains id=
//! ```
//!
//! * Blank lines and lines starting with `#` are ignored; surrounding
//!   whitespace is trimmed.
//! * The first other line is the magic word and the format version. Only
//!   [`FORMAT_VERSION`] is read; any other version is refused whole.
//! * `revision` (a whole number that only ever grows, by convention
//!   `YYYYMMDDNN`) and `updated` (`YYYY-MM-DD`) come next, before any vendor.
//! * `vendor <display name>` starts a vendor; every `match` line after it
//!   belongs to it. A vendor needs at least one `match`.
//! * `match <host>[/<path prefix>] [contains <text>]`: the host is a suffix
//!   (lower-case ASCII letters, digits, `-`, at least two labels) that also
//!   covers every subdomain; the optional path prefix starts at the first
//!   `/`; the optional `contains` text must occur in the path and query.
//! * Anything else is an error: an unknown keyword, a bad host, a line or a
//!   name too long, too many vendors or patterns. A list is used whole or
//!   not at all.

use std::fmt;

use super::list::{Rule, TrackerList};

/// The only format version this build reads.
pub const FORMAT_VERSION: u32 = 1;
/// The magic word on the version line.
const MAGIC: &str = "shide-tracker-list";
/// Largest list text accepted, in bytes.
pub const MAX_LIST_BYTES: usize = 512 * 1024;
/// Most vendors accepted in one list.
pub const MAX_VENDORS: usize = 5_000;
/// Most `match` patterns accepted in one list.
pub const MAX_PATTERNS: usize = 50_000;
/// Longest line accepted, in bytes.
const MAX_LINE_BYTES: usize = 512;
/// Longest vendor display name, in characters.
const MAX_NAME_CHARS: usize = 80;

/// Why a list text was refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ListError {
    /// The text is larger than [`MAX_LIST_BYTES`].
    TooLarge(usize),
    /// The version line is missing or names another format.
    UnsupportedFormat(String),
    /// A line breaks the format; the line number counts from 1.
    Invalid {
        /// The line number.
        line: usize,
        /// What is wrong.
        reason: String,
    },
    /// The header lacks `revision` or `updated`.
    MissingHeader(&'static str),
    /// More than [`MAX_VENDORS`] vendors or [`MAX_PATTERNS`] patterns.
    TooManyEntries,
    /// The list names no vendor at all.
    Empty,
}

impl fmt::Display for ListError {
    /// Describe the error in one line, for logs.
    ///
    /// Inputs: the error and the formatter. Returns the formatter's result.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ListError::TooLarge(bytes) => write!(f, "the list is {bytes} bytes, more than {MAX_LIST_BYTES}"),
            ListError::UnsupportedFormat(found) => {
                write!(f, "not a tracker list of format {FORMAT_VERSION}: {found:?}")
            }
            ListError::Invalid { line, reason } => write!(f, "line {line}: {reason}"),
            ListError::MissingHeader(field) => write!(f, "the header has no {field}"),
            ListError::TooManyEntries => {
                write!(f, "more than {MAX_VENDORS} vendors or {MAX_PATTERNS} patterns")
            }
            ListError::Empty => write!(f, "the list names no vendor"),
        }
    }
}

impl std::error::Error for ListError {}

/// Parse a list text.
///
/// Input: the whole file. Returns the list, or the first reason it is
/// refused (see the module documentation for the rules).
pub(crate) fn parse(text: &str) -> Result<TrackerList, ListError> {
    if text.len() > MAX_LIST_BYTES {
        return Err(ListError::TooLarge(text.len()));
    }
    let mut lines = text
        .lines()
        .enumerate()
        .map(|(index, line)| (index + 1, line.trim()))
        .filter(|(_, line)| !line.is_empty() && !line.starts_with('#'));
    let (_, version_line) = lines.next().ok_or_else(|| ListError::UnsupportedFormat(String::new()))?;
    if version_line.split_whitespace().collect::<Vec<_>>() != [MAGIC, "1"] {
        return Err(ListError::UnsupportedFormat(version_line.chars().take(60).collect()));
    }
    let mut revision: Option<u64> = None;
    let mut updated: Option<String> = None;
    let mut list = TrackerList::default();
    let mut current_has_match = true;
    for (number, line) in lines {
        let invalid = |reason: String| ListError::Invalid { line: number, reason };
        if line.len() > MAX_LINE_BYTES {
            return Err(invalid(format!("longer than {MAX_LINE_BYTES} bytes")));
        }
        let (keyword, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let rest = rest.trim();
        let in_header = list.vendors.is_empty();
        // Keywords are an open set read from untrusted text: anything not
        // listed is refused by the last arm.
        match keyword {
            "revision" if in_header && revision.is_none() => {
                revision = Some(rest.parse().map_err(|_| invalid(format!("bad revision {rest:?}")))?);
            }
            "updated" if in_header && updated.is_none() => {
                if !is_date(rest) {
                    return Err(invalid(format!("bad date {rest:?}, expected YYYY-MM-DD")));
                }
                updated = Some(rest.to_string());
            }
            "vendor" => {
                if revision.is_none() {
                    return Err(ListError::MissingHeader("revision"));
                }
                if updated.is_none() {
                    return Err(ListError::MissingHeader("updated"));
                }
                if !current_has_match {
                    return Err(invalid("the previous vendor has no match line".to_string()));
                }
                let name = check_name(rest).map_err(invalid)?;
                if list.vendors.len() >= MAX_VENDORS {
                    return Err(ListError::TooManyEntries);
                }
                list.vendors.push(name);
                current_has_match = false;
            }
            "match" => {
                let Some(vendor) = list.vendors.len().checked_sub(1) else {
                    return Err(invalid("match before any vendor".to_string()));
                };
                let (host, rule) = parse_match(rest, vendor).map_err(invalid)?;
                if list.pattern_count >= MAX_PATTERNS {
                    return Err(ListError::TooManyEntries);
                }
                list.by_host.entry(host).or_default().push(rule);
                list.pattern_count += 1;
                current_has_match = true;
            }
            _ => return Err(invalid(format!("unexpected {keyword:?}"))),
        }
    }
    if !current_has_match {
        return Err(ListError::Invalid {
            line: text.lines().count(),
            reason: "the last vendor has no match line".into(),
        });
    }
    list.revision = revision.ok_or(ListError::MissingHeader("revision"))?;
    list.updated = updated.ok_or(ListError::MissingHeader("updated"))?;
    if list.vendors.is_empty() {
        return Err(ListError::Empty);
    }
    Ok(list)
}

/// Check a vendor display name.
///
/// Input: the text after `vendor`. Returns it when it is 1 to 80
/// characters without control characters, else the reason.
fn check_name(name: &str) -> Result<String, String> {
    let count = name.chars().count();
    if count == 0 || count > MAX_NAME_CHARS {
        return Err(format!("a vendor name must be 1 to {MAX_NAME_CHARS} characters"));
    }
    if name.chars().any(char::is_control) {
        return Err("control character in a vendor name".to_string());
    }
    Ok(name.to_string())
}

/// Parse the text after `match`.
///
/// Inputs: the text and the index of the vendor it belongs to. Returns the
/// host suffix and the rule, or the reason the text is refused.
fn parse_match(text: &str, vendor: usize) -> Result<(String, Rule), String> {
    let mut words = text.split_whitespace();
    let target = words.next().ok_or("match needs a host")?;
    let contains = match (words.next(), words.next(), words.next()) {
        (None, _, _) => None,
        (Some("contains"), Some(needle), None) => Some(needle.to_string()),
        (Some(_), _, _) => return Err(format!("expected `contains <text>` after the host in {text:?}")),
    };
    let (host, path) = match target.find('/') {
        Some(slash) => (&target[..slash], &target[slash..]),
        None => (target, ""),
    };
    if !is_host_suffix(host) {
        return Err(format!("bad host {host:?}"));
    }
    Ok((host.to_string(), Rule { path_prefix: path.to_string(), contains, vendor }))
}

/// Whether text is a usable host suffix: lower-case ASCII letters, digits
/// and `-` in at least two non-empty labels, none starting or ending with `-`.
///
/// Input: the text. Returns the verdict.
fn is_host_suffix(host: &str) -> bool {
    let labels: Vec<&str> = host.split('.').collect();
    labels.len() >= 2
        && host.len() <= 253
        && labels.iter().all(|label| {
            !label.is_empty()
                && label.len() <= 63
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        })
}

/// Whether text is a `YYYY-MM-DD` date (digits in place, month 1 to 12, day
/// 1 to 31).
///
/// Input: the text. Returns the verdict.
fn is_date(text: &str) -> bool {
    let parts: Vec<&str> = text.split('-').collect();
    match parts.as_slice() {
        [year, month, day] => {
            let digits = |part: &str, len: usize| part.len() == len && part.bytes().all(|b| b.is_ascii_digit());
            digits(year, 4)
                && digits(month, 2)
                && digits(day, 2)
                && (1..=12).contains(&month.parse::<u32>().unwrap_or(0))
                && (1..=31).contains(&day.parse::<u32>().unwrap_or(0))
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A valid header followed by `body`.
    ///
    /// Input: the vendor lines. Returns the whole text.
    fn with_header(body: &str) -> String {
        format!("# c\nshide-tracker-list 1\nrevision 2026120100\nupdated 2026-12-01\n{body}")
    }

    #[test]
    fn a_small_list_parses() {
        let list = parse(&with_header(
            "\nvendor Mailchimp\nmatch list-manage.com/track/open\n  match mandrillapp.com contains id=\n\nvendor B\nmatch b.example\n",
        ))
        .unwrap();
        assert_eq!(
            (list.revision(), list.updated(), list.vendor_count(), list.pattern_count()),
            (2026120100, "2026-12-01", 2, 3)
        );
    }

    #[test]
    fn broken_lists_are_refused() {
        let invalid = |body: &str| matches!(parse(&with_header(body)), Err(ListError::Invalid { .. }));
        assert!(invalid("match a.example\n"), "match before vendor");
        assert!(invalid("vendor A\nvendor B\nmatch b.example\n"), "vendor without match");
        assert!(invalid("vendor A\n"), "last vendor without match");
        assert!(invalid("vendor A\nmatch example\n"), "one label");
        assert!(invalid("vendor A\nmatch Example.com\n"), "upper case");
        assert!(invalid("vendor A\nmatch *.example.com\n"), "wildcard");
        assert!(invalid("vendor A\nmatch a..example\n"), "empty label");
        assert!(invalid("vendor A\nmatch a.example extra\n"), "stray word");
        assert!(invalid("vendor A\nmatch a.example contains\n"), "contains without text");
        assert!(invalid("vendor A\nmatch a.example\nregex .*\n"), "unknown keyword");
        assert!(invalid("vendor A\nmatch a.example\nrevision 3\n"), "header after vendors");
        assert!(invalid(&format!("vendor {}\nmatch a.example\n", "n".repeat(81))), "long name");
        assert!(invalid(&format!("vendor A\nmatch a.example/{}\n", "p".repeat(600))), "long line");
        assert_eq!(parse(&with_header("")), Err(ListError::Empty));
        assert!(matches!(parse("shide-tracker-list 2\n"), Err(ListError::UnsupportedFormat(_))));
        assert!(matches!(parse("{\"json\": true}"), Err(ListError::UnsupportedFormat(_))));
        assert!(matches!(parse(""), Err(ListError::UnsupportedFormat(_))));
        assert_eq!(
            parse("shide-tracker-list 1\nupdated 2026-12-01\nvendor A\nmatch a.example\n"),
            Err(ListError::MissingHeader("revision"))
        );
        assert!(matches!(parse("shide-tracker-list 1\nrevision x\n"), Err(ListError::Invalid { line: 2, .. })));
        assert!(matches!(
            parse("shide-tracker-list 1\nrevision 1\nupdated 2026-13-01\n"),
            Err(ListError::Invalid { .. })
        ));
        assert!(matches!(parse(&" ".repeat(MAX_LIST_BYTES + 1)), Err(ListError::TooLarge(_))));
    }

    #[test]
    fn entry_counts_are_capped() {
        let many: String = (0..=MAX_VENDORS).map(|i| format!("vendor V{i}\nmatch v{i}.example\n")).collect();
        assert_eq!(parse(&with_header(&many)), Err(ListError::TooManyEntries));
    }
}
