//! The HTML inside an RTF body ([MS-OXRTFEX]).
//!
//! Outlook can keep an HTML body as RTF that shows the same text: the tags
//! are in `{\*\htmltag ...}` groups, and what only the RTF needs is between
//! `\htmlrtf` and `\htmlrtf0`. Leaving out the second and keeping the first
//! gives the HTML back.

use std::collections::HashMap;

use mail_parser::Charset;

use super::text::{charset_of, first_known};

/// The control word that says the RTF holds HTML.
const FROM_HTML: &[u8] = b"\\fromhtml1";
/// How far from the start that word may stand.
const HEADER_BYTES: usize = 1024;
/// The most groups open at once; real bodies need a few dozen.
const MAX_OPEN_GROUPS: usize = 1_000;
/// The most fonts remembered; real bodies need a few dozen.
const MAX_FONTS: usize = 1_000;

/// One item of an RTF file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Token<'a> {
    /// `{`.
    Open,
    /// `}`.
    Close,
    /// A control word and its number.
    Word(&'a [u8], Option<i32>),
    /// A control symbol: a backslash and one character that is no letter.
    Symbol(u8),
    /// A byte of text, written as it is or as `\'hh`.
    Byte(u8),
}

/// Take the next item off an RTF file.
///
/// Input: what is left of the file, left after the item (and after the bytes
/// that belong to `\bin`). Line ends between items mean nothing and are
/// skipped. Returns `None` at the end.
fn next_token<'a>(rest: &mut &'a [u8]) -> Option<Token<'a>> {
    let blank = rest.iter().take_while(|byte| matches!(byte, b'\r' | b'\n')).count();
    let input = &rest[blank..];
    let (&first, after) = input.split_first()?;
    let (token, after) = match first {
        b'{' => (Token::Open, after),
        b'}' => (Token::Close, after),
        b'\\' => {
            let (&symbol, after_symbol) = after.split_first()?;
            if symbol.is_ascii_alphabetic() {
                control_word(after)
            } else if symbol == b'\'' {
                let digits = after_symbol.get(..2).and_then(|digits| std::str::from_utf8(digits).ok());
                match digits.and_then(|digits| u8::from_str_radix(digits, 16).ok()) {
                    Some(byte) => (Token::Byte(byte), &after_symbol[2..]),
                    None => (Token::Symbol(symbol), after_symbol),
                }
            } else {
                (Token::Symbol(symbol), after_symbol)
            }
        }
        byte => (Token::Byte(byte), after),
    };
    *rest = after;
    Some(token)
}

/// Read a control word, its number and the space that ends it.
///
/// Input: the file from the word's first letter on. Returns the word and
/// what follows it; a number too large for the type is left out. The bytes
/// `\bin` announces are skipped with it.
fn control_word(input: &[u8]) -> (Token<'_>, &[u8]) {
    let letters = input.iter().take_while(|byte| byte.is_ascii_alphabetic()).count();
    let (word, after) = input.split_at(letters);
    let sign = usize::from(after.first() == Some(&b'-'));
    let digits = after[sign..].iter().take_while(|byte| byte.is_ascii_digit()).count();
    let (number, after) = after.split_at(if digits == 0 { 0 } else { sign + digits });
    let number = std::str::from_utf8(number).ok().and_then(|number| number.parse::<i32>().ok());
    let after = after.strip_prefix(b" ").unwrap_or(after);
    let binary = if word == b"bin" { usize::try_from(number.unwrap_or(0)).unwrap_or(0) } else { 0 };
    (Token::Word(word, number), after.get(binary..).unwrap_or_default())
}

/// What the text of a group is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Destination {
    /// Text of the page.
    Text,
    /// HTML markup.
    Markup,
    /// The list of fonts.
    Fonts,
    /// Something the HTML does not hold.
    Skipped,
}

/// What holds until the group ends.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Group {
    /// What the text is.
    destination: Destination,
    /// Whether the text is there for the RTF only.
    rtf_only: bool,
    /// The charset of the font in use.
    charset: Charset,
    /// How many items after `\u` stand in for its character.
    stand_ins: usize,
}

/// The HTML while it is put together.
struct Html {
    /// What is done.
    out: String,
    /// Bytes not converted yet, since a character may take several.
    pending: Vec<u8>,
    /// The charset of those bytes.
    charset: Charset,
    /// Whether those bytes are markup, else text.
    is_markup: bool,
    /// The first half of a character written as two `\u`.
    high_surrogate: Option<u16>,
}

impl Html {
    /// Convert the bytes that wait.
    fn flush(&mut self) {
        if self.high_surrogate.take().is_some() {
            self.out.push(char::REPLACEMENT_CHARACTER);
        }
        if !self.pending.is_empty() {
            let text = self.charset.decode(&self.pending).into_owned();
            self.pending.clear();
            self.push_text(&text, self.is_markup);
        }
    }

    /// Append converted text.
    ///
    /// Inputs: the text and whether it is markup; else its `&`, `<` and `>`
    /// are written so that they stay text.
    fn push_text(&mut self, text: &str, is_markup: bool) {
        for ch in text.chars() {
            match ch {
                '&' if !is_markup => self.out.push_str("&amp;"),
                '<' if !is_markup => self.out.push_str("&lt;"),
                '>' if !is_markup => self.out.push_str("&gt;"),
                ch => self.out.push(ch),
            }
        }
    }

    /// Take in a byte of text.
    ///
    /// Inputs: the byte and the group it stands in.
    fn byte(&mut self, byte: u8, group: &Group) {
        let is_markup = group.destination == Destination::Markup;
        if self.charset != group.charset || self.is_markup != is_markup || self.high_surrogate.is_some() {
            self.flush();
        }
        (self.charset, self.is_markup) = (group.charset, is_markup);
        self.pending.push(byte);
    }

    /// Take in the number of a `\u`: a UTF-16 unit, often written negative.
    ///
    /// Inputs: the number and whether it stands in markup.
    fn unit(&mut self, number: i32, is_markup: bool) {
        let unit = number as u16;
        let units = match self.high_surrogate.take() {
            Some(high) => vec![high, unit],
            None => {
                self.flush();
                vec![unit]
            }
        };
        if units.len() == 1 && (0xD800..0xDC00).contains(&unit) {
            self.high_surrogate = Some(unit);
            return;
        }
        self.push_text(&String::from_utf16_lossy(&units), is_markup);
    }
}

/// What a control word or symbol stands for in the HTML.
///
/// Input: the word. Returns the text, already written as HTML, or `None`
/// for a word that only says how the text looks.
fn written_as(word: &[u8]) -> Option<&'static str> {
    match word {
        b"par" | b"line" => Some("\r\n"),
        b"tab" => Some("\t"),
        b"lquote" => Some("&lsquo;"),
        b"rquote" => Some("&rsquo;"),
        b"ldblquote" => Some("&ldquo;"),
        b"rdblquote" => Some("&rdquo;"),
        b"bullet" => Some("&bull;"),
        b"endash" => Some("&ndash;"),
        b"emdash" => Some("&mdash;"),
        b"~" => Some("&nbsp;"),
        b"_" => Some("&shy;"),
        // Control words are an open-ended set; the others are formatting.
        _ => None,
    }
}

/// The charset of a font.
///
/// Inputs: the number `\fcharset` gives and the file's own charset, which
/// also holds for the numbers that name no charset.
fn font_charset(number: i32, default: Charset) -> Charset {
    let code_page = match number {
        0 => 1252,
        77 => 10000,
        128 => 932,
        129 => 949,
        134 => 936,
        136 => 950,
        161 => 1253,
        162 => 1254,
        163 => 1258,
        177 => 1255,
        178 => 1256,
        186 => 1257,
        204 => 1251,
        222 => 874,
        238 => 1250,
        // The number comes from the input: any other one says nothing.
        _ => return default,
    };
    charset_of(code_page).unwrap_or(default)
}

/// Take the HTML out of an RTF body.
///
/// Input: the RTF. Returns the HTML, or `None` when the RTF was not made
/// from HTML or nests its groups absurdly deep.
pub(super) fn html_of(rtf: &[u8]) -> Option<String> {
    let header = &rtf[..rtf.len().min(HEADER_BYTES)];
    memchr::memmem::find(header, FROM_HTML)?;
    let mut default = first_known(&[]);
    let mut fonts: HashMap<i32, Charset> = HashMap::new();
    let mut font = 0;
    let mut group = Group { destination: Destination::Text, rtf_only: false, charset: default, stand_ins: 1 };
    let mut outer: Vec<Group> = Vec::new();
    let mut html =
        Html { out: String::new(), pending: Vec::new(), charset: default, is_markup: false, high_surrogate: None };
    // Whether the last item was `\*`, and how many items to pass over.
    let (mut ignorable, mut skip) = (false, 0);
    let mut rest = rtf;
    while let Some(token) = next_token(&mut rest) {
        let was_ignorable = std::mem::take(&mut ignorable);
        let is_markup = group.destination == Destination::Markup;
        let is_shown = is_markup || (group.destination == Destination::Text && !group.rtf_only);
        match token {
            Token::Open => {
                if outer.len() == MAX_OPEN_GROUPS {
                    return None;
                }
                outer.push(group);
                skip = 0;
            }
            Token::Close => {
                group = outer.pop().unwrap_or(group);
                skip = 0;
            }
            Token::Byte(_) if skip > 0 => skip -= 1,
            Token::Byte(byte) => {
                if is_shown {
                    html.byte(byte, &group);
                }
            }
            Token::Symbol(b'*') => ignorable = true,
            Token::Symbol(byte @ (b'\\' | b'{' | b'}')) => {
                if skip > 0 {
                    skip -= 1;
                } else if is_shown {
                    html.byte(byte, &group);
                }
            }
            Token::Symbol(symbol) => {
                if let Some(text) = written_as(&[symbol]).filter(|_| is_shown) {
                    html.flush();
                    html.out.push_str(text);
                }
            }
            Token::Word(b"htmltag", _) if was_ignorable => group.destination = Destination::Markup,
            Token::Word(_, _) if was_ignorable => group.destination = Destination::Skipped,
            Token::Word(b"fonttbl", _) => group.destination = Destination::Fonts,
            Token::Word(b"colortbl" | b"stylesheet" | b"info" | b"pict" | b"object" | b"fldinst", _) => {
                group.destination = Destination::Skipped;
            }
            Token::Word(b"htmlrtf", number) => group.rtf_only = number != Some(0),
            Token::Word(b"ansicpg", number) => {
                let code_page = number.and_then(|number| u32::try_from(number).ok());
                default = first_known(&[code_page]);
                group.charset = default;
            }
            Token::Word(b"f", Some(number)) if group.destination == Destination::Fonts => font = number,
            Token::Word(b"f", Some(number)) => group.charset = fonts.get(&number).copied().unwrap_or(default),
            Token::Word(b"fcharset", Some(number)) if group.destination == Destination::Fonts => {
                if fonts.len() < MAX_FONTS {
                    fonts.insert(font, font_charset(number, default));
                }
            }
            Token::Word(b"plain", _) => group.charset = default,
            Token::Word(b"uc", number) => group.stand_ins = usize::try_from(number.unwrap_or(1)).unwrap_or(1),
            Token::Word(b"u", Some(number)) => {
                if is_shown {
                    html.unit(number, is_markup);
                }
                skip = group.stand_ins;
            }
            Token::Word(word, _) => {
                if let Some(text) = written_as(word).filter(|_| is_shown) {
                    html.flush();
                    html.out.push_str(text);
                }
            }
        }
    }
    html.flush();
    Some(html.out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// RTF as Outlook writes it. Inputs: the code page and what follows the
    /// header.
    fn outlook(code_page: u32, body: &str) -> Vec<u8> {
        format!(
            "{{\\rtf1\\ansi\\ansicpg{code_page}\\fromhtml1 \\deff0{{\\fonttbl\r\n{{\\f0\\fswiss Arial;}}\r\n\
             {{\\f1\\fmodern\\fcharset204 Courier New;}}}}\r\n{{\\colortbl\\red0\\green0\\blue0;}}\r\n\
             \\uc1\\pard\\plain\\deftab360 \\f0\\fs24 \r\n{body}}}"
        )
        .into_bytes()
    }

    #[test]
    fn tags_and_text_come_back_without_what_only_the_rtf_needs() {
        let rtf = outlook(
            1252,
            "{\\*\\htmltag19 <html>}{\\*\\htmltag34 \\par }{\\*\\htmltag64 <p class=\"a\">}\\htmlrtf {\\htmlrtf0 \r\n\
             Fish {\\*\\htmltag84 &amp;}\\htmlrtf &\\htmlrtf0  chips{\\*\\htmltag84 <b>}\\htmlrtf {\\b\\htmlrtf0 1 < 2\
             \\htmlrtf }\\htmlrtf0{\\*\\htmltag92 </b>}{\\*\\mhtmltag64 <x>}\\htmlrtf\\par}\\htmlrtf0\r\n\
             {\\*\\htmltag72 </p>}{\\*\\htmltag27 </html>}",
        );
        assert_eq!(html_of(&rtf).unwrap(), "<html>\r\n<p class=\"a\">Fish &amp; chips<b>1 &lt; 2</b></p></html>");
    }

    #[test]
    fn text_is_read_in_the_charset_of_its_font() {
        let rtf = outlook(1252, "caf\\'e9 {\\f1 \\'cf\\'f0\\'e8\\'e2\\'e5\\'f2} \\'e9 \\{x\\}\\~y");
        assert_eq!(html_of(&rtf).unwrap(), "café Привет é {x}&nbsp;y");
        assert_eq!(html_of(&outlook(932, "\\'83n\\'83\\'8d")).unwrap(), "ハロ");
    }

    #[test]
    fn unicode_replaces_its_stand_ins() {
        let rtf = outlook(1252, "\\u1055?\\u-3917?\\u-8707? {\\uc2\\u8364\\'80\\'80}\\u60?a{\\uc0\\u8364}b\\u-10179?.");
        assert_eq!(html_of(&rtf).unwrap(), "П\u{F0B3}\u{FFFD} €&lt;a€b\u{FFFD}.");
        assert_eq!(html_of(&outlook(1252, "\\u-10179?\\u-8704?")).unwrap(), "😀");
    }

    #[test]
    fn rtf_that_was_not_html_is_left_alone() {
        assert_eq!(html_of(b"{\\rtf1\\ansi Hello}"), None);
        assert_eq!(html_of(b""), None);
    }

    #[test]
    fn damaged_rtf_ends_without_a_panic() {
        let rtf = outlook(1252, "{\\*\\htmltag64 <p>}\\'e9\\u8364?\\bin99999999 x");
        for len in 0..rtf.len() {
            let _ = html_of(&rtf[..len]);
        }
        let _ = html_of(&outlook(1252, "}}}}\\'zz\\u\\uc-5\\f\\u99999999999 \\bin-1 x"));
        assert_eq!(html_of(&outlook(1252, &"{".repeat(MAX_OPEN_GROUPS + 1))), None);
    }
}
