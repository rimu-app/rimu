//! Giving a built message a new `Date` header.
//!
//! A message is built when it is queued. One the user scheduled for later
//! ("Send Later") is handed to the server at another time: at its time, at
//! once ("Send now"), or late, when the app was closed. Its `Date` is set
//! again then, so the recipient sees when it was really sent and never a
//! date in the future.

use mail_builder::headers::date::Date;

/// Replace the `Date` header of a raw message.
///
/// Inputs: the message (RFC 5322 bytes) and the new date, Unix seconds.
/// Only the header section is touched: the first `Date` field there, with
/// any folded continuation lines, is rewritten in place as the builder
/// writes it (UTC); a message with no `Date` field gets one as its first
/// header. The body and every other header keep their bytes. Returns the
/// new message.
pub fn redate(raw: &[u8], date: i64) -> Vec<u8> {
    let field = format!("Date: {}\r\n", Date::new(date).to_rfc822());
    let mut out = Vec::with_capacity(raw.len() + field.len());
    let mut at = 0;
    let mut replaced = false;
    let mut skipping = false;
    while at < raw.len() {
        let end = raw[at..].iter().position(|&b| b == b'\n').map_or(raw.len(), |i| at + i + 1);
        let line = &raw[at..end];
        if line == b"\r\n" || line == b"\n" {
            // The end of the headers: the rest is the body.
            break;
        }
        let folded = line.first().is_some_and(|b| *b == b' ' || *b == b'\t');
        if skipping && folded {
            at = end;
            continue;
        }
        skipping = false;
        if !replaced && !folded && line.len() >= 5 && line[..5].eq_ignore_ascii_case(b"date:") {
            out.extend_from_slice(field.as_bytes());
            replaced = true;
            skipping = true;
        } else {
            out.extend_from_slice(line);
        }
        at = end;
    }
    if !replaced {
        let mut with_date = field.into_bytes();
        with_date.extend_from_slice(&out);
        out = with_date;
    }
    out.extend_from_slice(&raw[at..]);
    out
}

#[cfg(test)]
mod tests {
    use super::redate;
    use crate::{no_extract, parse_message};

    /// The date changes; every other byte stays.
    #[test]
    fn the_date_header_is_replaced_and_nothing_else() {
        let raw = b"Message-ID: <a@x>\r\nDate: Wed, 2 Dec 2026 08:00:00 +0000\r\nSubject: Date: not this\r\n\r\nDate: nor this\r\n";
        let out = redate(raw, 1_796_117_400);
        let text = String::from_utf8(out.clone()).unwrap();
        assert_eq!(
            text,
            "Message-ID: <a@x>\r\nDate: Tue, 1 Dec 2026 09:30:00 +0000\r\nSubject: Date: not this\r\n\r\nDate: nor this\r\n"
        );
        assert_eq!(parse_message(&out, &no_extract).unwrap().date, Some(1_796_117_400));
    }

    /// A folded date is replaced whole, any case of the name; a message without one gets one.
    #[test]
    fn folded_and_missing_dates() {
        let folded = b"dAtE: Wed, 2 Dec 2026\r\n\t08:00:00 +0000\r\nSubject: s\r\n\r\nbody";
        assert_eq!(
            String::from_utf8(redate(folded, 1_796_117_400)).unwrap(),
            "Date: Tue, 1 Dec 2026 09:30:00 +0000\r\nSubject: s\r\n\r\nbody"
        );
        let none = b"Subject: s\r\n\r\nbody";
        assert_eq!(
            String::from_utf8(redate(none, 1_796_117_400)).unwrap(),
            "Date: Tue, 1 Dec 2026 09:30:00 +0000\r\nSubject: s\r\n\r\nbody"
        );
        let headers_only = b"Subject: s\r\nDate: x";
        assert_eq!(
            String::from_utf8(redate(headers_only, 1_796_117_400)).unwrap(),
            "Subject: s\r\nDate: Tue, 1 Dec 2026 09:30:00 +0000\r\n"
        );
    }
}
