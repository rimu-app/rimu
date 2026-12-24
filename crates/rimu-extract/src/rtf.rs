//! A simple RTF control-word stripper.

use encoding_rs::{Encoding, BIG5, EUC_KR, GBK, SHIFT_JIS, WINDOWS_1251, WINDOWS_1252};

/// Control words that introduce a destination whose content is not body text.
const SKIP_DESTINATIONS: [&str; 15] = [
    "fonttbl",
    "colortbl",
    "stylesheet",
    "info",
    "pict",
    "header",
    "footer",
    "themedata",
    "datastore",
    "listtable",
    "listoverridetable",
    "generator",
    "rsidtbl",
    "latentstyles",
    "fldinst",
];

/// The encoding of the ANSI code page an RTF file declares.
///
/// Input: the whole file as text. Returns the encoding of the code page
/// after the first `\ansicpg`: Cyrillic (1251), Japanese (932), Chinese (936
/// and 950) or Korean (949). Any other number, and a file without one, is
/// read as Western European (1252).
fn declared_encoding(text: &str) -> &'static Encoding {
    let after = text.split_once("\\ansicpg").map_or("", |(_, after)| after);
    let digits = after.find(|c: char| !c.is_ascii_digit()).unwrap_or(after.len());
    // Code pages are an open-ended set, so the last arm is a deliberate fallback.
    match &after[..digits] {
        "1251" => WINDOWS_1251,
        "932" => SHIFT_JIS,
        "936" => GBK,
        "949" => EUC_KR,
        "950" => BIG5,
        _ => WINDOWS_1252,
    }
}

/// Output accumulator that batches code-page bytes so multi-byte text decodes correctly.
struct Sink {
    out: String,
    pending: Vec<u8>,
    enc: &'static Encoding,
}

impl Sink {
    /// Decode and append any buffered code-page bytes.
    fn flush(&mut self) {
        if !self.pending.is_empty() {
            let (s, _) = self.enc.decode_without_bom_handling(&self.pending);
            self.out.push_str(&s);
            self.pending.clear();
        }
    }

    /// Append a literal character, flushing buffered bytes first.
    fn push_char(&mut self, c: char) {
        self.flush();
        self.out.push(c);
    }
}

/// Convert RTF bytes into plain text.
///
/// Behavior: skips font/color tables, `{\*...}` destinations and pictures;
/// maps `\par`, `\line`, `\tab`; decodes `\'hh` using the declared ANSI code
/// page (see [`declared_encoding`]) and `\uN` Unicode escapes.
/// Inputs: raw RTF bytes. Returns the text (not yet whitespace-normalized).
pub fn extract_rtf(data: &[u8]) -> String {
    let enc = declared_encoding(&String::from_utf8_lossy(data));
    let b = data;
    let mut sink = Sink { out: String::new(), pending: Vec::new(), enc };
    let mut stack: Vec<bool> = Vec::new();
    let mut skip = false;
    let mut uc: usize = 1;
    let mut skip_chars: usize = 0;
    let mut i = 0usize;
    while i < b.len() {
        match b[i] {
            b'{' => {
                stack.push(skip);
                i += 1;
            }
            b'}' => {
                skip = stack.pop().unwrap_or(false);
                i += 1;
            }
            b'\r' | b'\n' => i += 1,
            b'\\' => {
                i += 1;
                let Some(&c) = b.get(i) else { break };
                if c.is_ascii_alphabetic() {
                    let start = i;
                    while i < b.len() && b[i].is_ascii_alphabetic() {
                        i += 1;
                    }
                    let word = String::from_utf8_lossy(&b[start..i]).into_owned();
                    let pstart = i;
                    if b.get(i) == Some(&b'-') {
                        i += 1;
                    }
                    while i < b.len() && b[i].is_ascii_digit() {
                        i += 1;
                    }
                    let param: Option<i32> = String::from_utf8_lossy(&b[pstart..i]).parse::<i32>().ok();
                    if b.get(i) == Some(&b' ') {
                        i += 1;
                    }
                    if SKIP_DESTINATIONS.contains(&word.as_str()) {
                        skip = true;
                    } else if !skip {
                        match word.as_str() {
                            "par" | "line" | "sect" | "page" => sink.push_char('\n'),
                            "tab" => sink.push_char('\t'),
                            "uc" => uc = param.unwrap_or(1).clamp(0, 8) as usize,
                            "u" => {
                                let n = param.unwrap_or(0);
                                let code = if n < 0 { n + 65536 } else { n } as u32;
                                sink.push_char(char::from_u32(code).unwrap_or('\u{FFFD}'));
                                skip_chars = uc;
                            }
                            _ => {}
                        }
                    }
                } else {
                    i += 1;
                    match c {
                        b'*' => skip = true,
                        b'\'' => {
                            let hex = b.get(i..i + 2).and_then(|h| std::str::from_utf8(h).ok());
                            i = (i + 2).min(b.len());
                            if let Some(v) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                                if skip_chars > 0 {
                                    skip_chars -= 1;
                                } else if !skip {
                                    sink.pending.push(v);
                                }
                            }
                        }
                        b'~' if !skip => sink.push_char(' '),
                        b'\\' | b'{' | b'}' if !skip => {
                            if skip_chars > 0 {
                                skip_chars -= 1;
                            } else {
                                sink.pending.push(c);
                            }
                        }
                        _ => {}
                    }
                }
            }
            byte => {
                i += 1;
                if skip {
                    continue;
                }
                if skip_chars > 0 {
                    skip_chars -= 1;
                } else {
                    // An ASCII byte too: it can be the second half of a
                    // two-byte character, and otherwise decodes to itself.
                    sink.pending.push(byte);
                }
            }
        }
    }
    sink.flush();
    sink.out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cp1251_hex_escapes() {
        let rtf = r"{\rtf1\ansi\ansicpg1251 \'cf\'f0\'e8\'e2\'e5\'f2}";
        assert_eq!(extract_rtf(rtf.as_bytes()), "Привет");
    }

    #[test]
    fn two_byte_code_pages() {
        // The second byte of a character may be written as a plain letter.
        assert_eq!(extract_rtf(br"{\rtf1\ansi\ansicpg932 \'83n\'83\'8d\'81[ RTF}"), "ハロー RTF");
        assert_eq!(extract_rtf(br"{\rtf1\ansi\ansicpg936 \'c4\'e3\'ba\'c3}"), "你好");
        assert_eq!(extract_rtf(br"{\rtf1\ansi\ansicpg949 \'be\'c8\'b3\'e7}"), "안녕");
        assert_eq!(extract_rtf(br"{\rtf1\ansi\ansicpg950 \'a7A\'a6n}"), "你好");
    }

    #[test]
    fn truncated_input_does_not_panic() {
        let _ = extract_rtf(b"{\\rtf1\\u");
        let _ = extract_rtf(b"{\\rtf1\\'4");
        let _ = extract_rtf(b"\\");
    }
}
