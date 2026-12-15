//! Every field of a message's header block, for showing the headers as
//! they arrived.
//!
//! `mail-parser` reads the fields it knows into typed values and merges or
//! drops what it does not need; a "show all headers" view needs each field
//! exactly once per occurrence, in the order the file has them, with its
//! name as written. This module splits the header block itself, unfolds the
//! values and decodes RFC 2047 encoded words, using `mail-parser`'s charset
//! tables for the text.

use mail_parser::Charset;

use crate::header_fields::MAX_HEADER_BYTES;

/// The longest charset name an encoded word may carry. Real names are under
/// twenty characters; this keeps a hostile one from being looked up.
const MAX_CHARSET_LEN: usize = 64;

/// One field of a message's header block.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeaderField {
    /// The field name as written, without the colon (`Received`,
    /// `X-Mailer`).
    pub name: String,
    /// The value: unfolded, trimmed, with encoded words decoded.
    pub value: String,
}

/// List the fields of a message's top header block, in file order.
///
/// Input: the raw message. The header block ends at the first empty line
/// (or the end of the input, or after its first megabyte); the body is not
/// read. Lines may end in CRLF or LF alone; a CR anywhere else counts as a
/// space. A line that starts with a space or tab continues the field above
/// it: the line break goes and the whitespace around the fold becomes one
/// space. A line with no colon, or whose name is empty or has whitespace
/// inside it, is not a field and is skipped with its continuation lines;
/// so is an mbox `From ` line at the very top. Bytes that are not UTF-8 are
/// read lossily, and RFC 2047 encoded words (`=?charset?B?…?=` and `?Q?`)
/// are decoded, see [`decode_encoded_words`]. Returns the fields with
/// duplicates kept (every `Received`), nothing sorted or merged; an empty
/// list for input with no fields. Never panics, and the work is linear in
/// the size of the header block.
pub fn header_list(raw: &[u8]) -> Vec<HeaderField> {
    let block = &raw[..raw.len().min(MAX_HEADER_BYTES)];
    let mut fields: Vec<HeaderField> = Vec::new();
    let mut current: Option<(Vec<u8>, Vec<u8>)> = None;
    for (number, line) in block.split(|&byte| byte == b'\n').enumerate() {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.is_empty() {
            break;
        }
        if number == 0 && line.starts_with(b"From ") {
            continue;
        }
        if line[0] == b' ' || line[0] == b'\t' {
            if let Some((_, value)) = current.as_mut() {
                let kept = value.trim_ascii_end().len();
                value.truncate(kept);
                value.push(b' ');
                value.extend_from_slice(line.trim_ascii_start());
            }
            continue;
        }
        fields.extend(current.take().map(finish_field));
        current = split_field(line);
    }
    fields.extend(current.map(finish_field));
    fields
}

/// Split the first line of a field into its name and the start of its value.
///
/// Input: the line without its line break. Returns the name (whitespace
/// before the colon dropped) and the bytes after the colon, or `None` when
/// the line has no colon or the name is empty or has whitespace inside it.
fn split_field(line: &[u8]) -> Option<(Vec<u8>, Vec<u8>)> {
    let colon = line.iter().position(|&byte| byte == b':')?;
    let name = line[..colon].trim_ascii_end();
    if name.is_empty() || name.iter().any(|byte| byte.is_ascii_whitespace() || byte.is_ascii_control()) {
        return None;
    }
    Some((name.to_vec(), line[colon + 1..].to_vec()))
}

/// Turn a collected field into its final form.
///
/// Input: the name and the unfolded value bytes. A CR left inside the value
/// becomes a space, the value is trimmed, both are read as UTF-8 (lossily)
/// and the value's encoded words are decoded. Returns the field.
fn finish_field((name, mut value): (Vec<u8>, Vec<u8>)) -> HeaderField {
    for byte in value.iter_mut() {
        if *byte == b'\r' {
            *byte = b' ';
        }
    }
    let text = String::from_utf8_lossy(value.trim_ascii());
    HeaderField {
        name: String::from_utf8_lossy(&name).into_owned(),
        value: decode_encoded_words(&text).trim().to_string(),
    }
}

/// An encoded word read from a header value.
struct EncodedWord<'a> {
    /// The charset name, without an RFC 2231 language suffix.
    charset: &'a str,
    /// The decoded bytes, still in that charset.
    bytes: Vec<u8>,
}

/// Decode the RFC 2047 encoded words in a header value.
///
/// Input: the unfolded value. An encoded word is `=?charset?B?text?=` or
/// `?Q?` (either letter case), with no whitespace inside; one is decoded
/// wherever it stands in the text. Whitespace between two encoded words is
/// dropped, as RFC 2047 says, and the bytes of adjacent words in the same
/// charset are joined before they are converted, so a character split
/// between two words comes out whole. A word that is malformed (bad
/// Base64 or `=XX` escape, no closing `?=`) or whose charset is unknown or
/// one that cannot be converted here (the multi-byte East Asian charsets,
/// which `mail-parser` decodes only with its `full_encoding` feature) is
/// left as written. Returns the decoded text.
pub(crate) fn decode_encoded_words(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    // The bytes of the encoded words just read, with their charset; only
    // whitespace has followed them in `value[literal_start..]`.
    let mut pending: Option<(Charset, Vec<u8>)> = None;
    // Where the text not yet copied to `out` starts.
    let mut literal_start = 0;
    let mut index = 0;
    // No encoded word that starts before this offset can be closed.
    let mut unclosed_until = 0;
    while index < value.len() {
        let rest = &value[index..];
        let read =
            if rest.starts_with("=?") && index >= unclosed_until { read_encoded_word(rest) } else { WordRead::NoWord };
        let (length, word) = match read {
            WordRead::NoWord => {
                index += rest.chars().next().map_or(1, char::len_utf8);
                continue;
            }
            WordRead::Unclosed { stop } => {
                unclosed_until = index + stop;
                index += 2;
                continue;
            }
            WordRead::Word { length, decoded } => (length, decoded),
        };
        let converted = word.and_then(|word| charset_of(word.charset).map(|charset| (charset, word.bytes)));
        let Some((charset, bytes)) = converted else {
            // Malformed or not convertible: the whole word stays as written.
            index += length;
            continue;
        };
        let between = &value[literal_start..index];
        let joins = pending.is_some() && between.chars().all(char::is_whitespace);
        if !joins {
            flush(&mut out, &mut pending);
            out.push_str(between);
        }
        match pending.as_mut() {
            Some((current, buffer)) if *current == charset => buffer.extend_from_slice(&bytes),
            Some(_) | None => {
                flush(&mut out, &mut pending);
                pending = Some((charset, bytes));
            }
        }
        index += length;
        literal_start = index;
    }
    flush(&mut out, &mut pending);
    out.push_str(&value[literal_start..]);
    out
}

/// Convert the pending encoded-word bytes to text and append them.
///
/// Inputs: the output and the pending charset and bytes, which are taken.
fn flush(out: &mut String, pending: &mut Option<(Charset, Vec<u8>)>) {
    if let Some((charset, bytes)) = pending.take() {
        out.push_str(&charset.decode(&bytes));
    }
}

/// What starts at a `=?` in a header value.
enum WordRead<'a> {
    /// No encoded word: there is no `?` after the charset, or no single
    /// encoding letter followed by `?`. Move on by one character.
    NoWord,
    /// The word's shape starts but no `?=` closes it before whitespace or
    /// the end of the value, at this byte offset from the `=?`. No word that
    /// starts before that offset can close either.
    Unclosed {
        /// Offset of the whitespace or end that stopped the search.
        stop: usize,
    },
    /// A complete word shape.
    Word {
        /// Its length in bytes, from `=?` to `?=`.
        length: usize,
        /// Its charset and decoded bytes; `None` when the charset name is
        /// empty or too long, the encoding is not `B` or `Q`, or the text
        /// does not decode.
        decoded: Option<EncodedWord<'a>>,
    },
}

/// Read an encoded word at the start of `text`.
///
/// Input: text starting with `=?`. The closing `?=` is the first one after
/// the encoding letter's `?`, and the encoded text may hold no whitespace.
/// Returns what is there (see [`WordRead`]).
fn read_encoded_word(text: &str) -> WordRead<'_> {
    let body = &text[2..];
    let Some(charset_end) = body.find(|c: char| c == '?' || c.is_whitespace()) else {
        return WordRead::NoWord;
    };
    if !body[charset_end..].starts_with('?') {
        return WordRead::NoWord;
    }
    let charset = &body[..charset_end];
    let mut letters = body[charset_end + 1..].chars();
    let Some(encoding) = letters.next() else {
        return WordRead::NoWord;
    };
    if letters.next() != Some('?') {
        return WordRead::NoWord;
    }
    let encoded_start = charset_end + 1 + encoding.len_utf8() + 1;
    let area = &body.as_bytes()[encoded_start..];
    let mut close = None;
    for (offset, &byte) in area.iter().enumerate() {
        if byte.is_ascii_whitespace() {
            break;
        }
        if byte == b'?' && area.get(offset + 1) == Some(&b'=') {
            close = Some(offset);
            break;
        }
    }
    let Some(close) = close else {
        let stop = area.iter().position(u8::is_ascii_whitespace).unwrap_or(area.len());
        return WordRead::Unclosed { stop: 2 + encoded_start + stop };
    };
    let length = 2 + encoded_start + close + 2;
    let encoded = &area[..close];
    let charset = charset.split('*').next().unwrap_or_default();
    if charset.is_empty() || charset.len() > MAX_CHARSET_LEN {
        return WordRead::Word { length, decoded: None };
    }
    let bytes = match encoding {
        'b' | 'B' => decode_base64(encoded),
        'q' | 'Q' => decode_q(encoded),
        _ => None,
    };
    WordRead::Word { length, decoded: bytes.map(|bytes| EncodedWord { charset, bytes }) }
}

/// The charset to convert an encoded word's bytes with.
///
/// Input: the charset name. Returns `None` for an unknown name and for the
/// multi-byte charsets `mail-parser` converts only with its `full_encoding`
/// feature (without it they would come out as UTF-8 garbage).
fn charset_of(name: &str) -> Option<Charset> {
    let charset = Charset::from_label(name.as_bytes())?;
    let needs_full_encoding = matches!(
        charset,
        Charset::ShiftJis
            | Charset::Big5
            | Charset::EucJp
            | Charset::EucKr
            | Charset::Gb18030
            | Charset::Gbk
            | Charset::Iso2022Jp
            | Charset::Ibm866
            | Charset::XMacCyrillic
            | Charset::XUserDefined
            | Charset::Replacement
    );
    (!needs_full_encoding).then_some(charset)
}

/// Decode the text of a `Q` encoded word.
///
/// Input: the encoded text. `_` is a space and `=XX` a byte in hex; any
/// other byte stands for itself. Returns the bytes, or `None` when an `=`
/// is not followed by two hex digits.
fn decode_q(text: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(text.len());
    let mut index = 0;
    while index < text.len() {
        match text[index] {
            b'_' => out.push(b' '),
            b'=' => {
                let high = hex_value(*text.get(index + 1)?)?;
                let low = hex_value(*text.get(index + 2)?)?;
                out.push(high << 4 | low);
                index += 2;
            }
            byte => out.push(byte),
        }
        index += 1;
    }
    Some(out)
}

/// The value of one hex digit.
///
/// Input: an ASCII byte. Returns 0 to 15, or `None` for anything else.
fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

/// Decode the text of a `B` encoded word.
///
/// Input: the encoded text, standard Base64 alphabet. Trailing `=` padding
/// is optional. Returns the bytes, or `None` for a character outside the
/// alphabet, padding in the middle, or a length that cannot be Base64.
fn decode_base64(text: &[u8]) -> Option<Vec<u8>> {
    let data = text.strip_suffix(b"==").or_else(|| text.strip_suffix(b"=")).unwrap_or(text);
    if data.len() % 4 == 1 {
        return None;
    }
    let mut out = Vec::with_capacity(data.len() * 3 / 4);
    let mut buffer: u32 = 0;
    let mut bits = 0;
    for &byte in data {
        buffer = buffer << 6 | u32::from(base64_value(byte)?);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    Some(out)
}

/// The value of one Base64 character.
///
/// Input: an ASCII byte. Returns 0 to 63, or `None` outside the alphabet.
fn base64_value(byte: u8) -> Option<u8> {
    match byte {
        b'A'..=b'Z' => Some(byte - b'A'),
        b'a'..=b'z' => Some(byte - b'a' + 26),
        b'0'..=b'9' => Some(byte - b'0' + 52),
        b'+' => Some(62),
        b'/' => Some(63),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The fields of a raw message as (name, value) pairs, for comparing.
    fn pairs(raw: &[u8]) -> Vec<(String, String)> {
        header_list(raw).into_iter().map(|field| (field.name, field.value)).collect()
    }

    /// Build the expected (name, value) pairs from string slices.
    fn expected(list: &[(&str, &str)]) -> Vec<(String, String)> {
        list.iter().map(|(name, value)| (name.to_string(), value.to_string())).collect()
    }

    #[test]
    fn a_folded_received_field_over_three_lines_is_one_value() {
        let raw = b"Received: from mx.example.com (mx.example.com [192.0.2.1])\r\n\
                    \tby mail.example.org with ESMTPS id abc123   \r\n        \
                    for <me@example.org>; Mon, 16 Nov 2026 10:00:00 +0000\r\n\
                    Subject: Hi\r\n\r\nBody: not a field\r\n";
        assert_eq!(
            pairs(raw),
            expected(&[
                (
                    "Received",
                    "from mx.example.com (mx.example.com [192.0.2.1]) by mail.example.org with ESMTPS id abc123 \
                     for <me@example.org>; Mon, 16 Nov 2026 10:00:00 +0000",
                ),
                ("Subject", "Hi"),
            ])
        );
    }

    #[test]
    fn encoded_words_are_decoded_in_b_and_q() {
        let raw = "Subject: =?UTF-8?B?0J/RgNC40LLQtdGC?=\r\n\
                   X-Q: =?iso-8859-1?q?caf=E9_cr=E8me?= au lait\r\n\
                   From: =?utf-8?Q?Ren=C3=A9e?= <renee@example.com>\r\n\r\n";
        assert_eq!(
            pairs(raw.as_bytes()),
            expected(&[("Subject", "Привет"), ("X-Q", "café crème au lait"), ("From", "Renée <renee@example.com>")])
        );
    }

    #[test]
    fn adjacent_encoded_words_are_joined_without_the_space_between() {
        // "Привет мир" split in the middle of a two-byte character.
        let raw = b"Subject: =?UTF-8?B?0J/RgNC40LLQtdGCINC8?=\r\n =?UTF-8?B?0LjRgA==?= and =?UTF-8?Q?more?=\r\n\r\n";
        assert_eq!(pairs(raw), expected(&[("Subject", "Привет мир and more")]));
        let mixed = b"Subject: =?ISO-8859-1?Q?a=E9?=   =?UTF-8?Q?=C3=A9b?=\r\n\r\n";
        assert_eq!(pairs(mixed), expected(&[("Subject", "aééb")]));
    }

    #[test]
    fn malformed_and_unknown_encoded_words_stay_as_written() {
        let raw = b"A: =?x-unknown-charset?Q?abc?=\r\nB: =?UTF-8?Q?bad=Z1?=\r\nC: =?UTF-8?B?#$%?=\r\n\
                    D: =?UTF-8?X?abc?=\r\nE: =?UTF-8?Q?no end\r\nF: =?Shift_JIS?B?gqA=?=\r\nG: =?\r\n\r\n";
        assert_eq!(
            pairs(raw),
            expected(&[
                ("A", "=?x-unknown-charset?Q?abc?="),
                ("B", "=?UTF-8?Q?bad=Z1?="),
                ("C", "=?UTF-8?B?#$%?="),
                ("D", "=?UTF-8?X?abc?="),
                ("E", "=?UTF-8?Q?no end"),
                ("F", "=?Shift_JIS?B?gqA=?="),
                ("G", "=?"),
            ])
        );
    }

    #[test]
    fn duplicates_keep_their_order_and_name_case() {
        let raw = b"Received: one\r\nX-Spam: no\r\nreceived: two\r\nRECEIVED: three\r\n\r\n";
        assert_eq!(
            pairs(raw),
            expected(&[("Received", "one"), ("X-Spam", "no"), ("received", "two"), ("RECEIVED", "three")])
        );
    }

    #[test]
    fn lf_only_line_ends_and_a_missing_blank_line_work() {
        let raw = b"From: a@example.com\nSubject: one\n two\n\nTo: body@example.com\n";
        assert_eq!(pairs(raw), expected(&[("From", "a@example.com"), ("Subject", "one two")]));
        let no_blank = b"From: a@example.com\r\nSubject: last";
        assert_eq!(pairs(no_blank), expected(&[("From", "a@example.com"), ("Subject", "last")]));
    }

    #[test]
    fn lines_that_are_not_fields_are_skipped() {
        let raw = b"From sender@example.com Mon Nov 16 10:00:00 2026\r\nnot a field\r\n continued\r\n\
                    Subject: kept\r\n: no name\r\nbad name: x\r\nX-Empty:\r\nX-Lone: a\rb\r\n\r\n";
        assert_eq!(pairs(raw), expected(&[("Subject", "kept"), ("X-Empty", ""), ("X-Lone", "a b")]));
        assert!(header_list(b" leading continuation\r\n\r\n").is_empty());
    }

    #[test]
    fn invalid_utf8_is_read_lossily() {
        let raw = b"Subject: caf\xe9 \xff\r\nX\xfe: v\r\n\r\n";
        assert_eq!(pairs(raw), expected(&[("Subject", "caf\u{fffd} \u{fffd}"), ("X\u{fffd}", "v")]));
    }

    #[test]
    fn empty_and_headerless_input_has_no_fields() {
        assert!(header_list(b"").is_empty());
        assert!(header_list(b"\r\n\r\nSubject: in the body").is_empty());
        assert!(header_list(b"just some words without a colon").is_empty());
    }

    #[test]
    fn hostile_input_never_panics() {
        let mut seed: u64 = 0x9e37_79b9_7f4a_7c15;
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        let alphabet = b"=?QqBb_:\r\n \tAa0+/\xc3\xa9\xff";
        for round in 0..3_000 {
            let length = (next() % 300) as usize;
            let bytes: Vec<u8> = (0..length)
                .map(|_| {
                    let pick = next();
                    if round % 2 == 0 {
                        pick as u8
                    } else {
                        alphabet[(pick % alphabet.len() as u64) as usize]
                    }
                })
                .collect();
            let _ = header_list(&bytes);
        }
        let repeated = "Subject: ".to_string() + &"=?".repeat(50_000) + &"=?a?Q?".repeat(20_000);
        let _ = header_list(repeated.as_bytes());
    }
}
