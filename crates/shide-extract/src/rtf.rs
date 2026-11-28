//! A simple RTF control-word stripper.

use encoding_rs::{Encoding, WINDOWS_1251, WINDOWS_1252};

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
/// page (1251 or, by default, 1252) and `\uN` Unicode escapes.
/// Inputs: raw RTF bytes. Returns the text (not yet whitespace-normalized).
pub fn extract_rtf(data: &[u8]) -> String {
    let text = String::from_utf8_lossy(data);
    let enc = if text.contains("\\ansicpg1251") { WINDOWS_1251 } else { WINDOWS_1252 };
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
                                sink.push_char(char::from(c));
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
                } else if byte.is_ascii() {
                    sink.push_char(char::from(byte));
                } else {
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
    fn truncated_input_does_not_panic() {
        let _ = extract_rtf(b"{\\rtf1\\u");
        let _ = extract_rtf(b"{\\rtf1\\'4");
        let _ = extract_rtf(b"\\");
    }
}
