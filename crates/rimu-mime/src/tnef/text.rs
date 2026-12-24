//! Text as a TNEF stream holds it: UTF-16, or bytes in a Windows code page.

use mail_parser::Charset;

/// The code page text is read in when the stream names none that is known.
const DEFAULT_CODE_PAGE: Charset = Charset::Windows1252;

/// A string of the stream, not converted yet: the code page it is in may be
/// named only further on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum RawText<'a> {
    /// Bytes in the message's code page.
    CodePage(&'a [u8]),
    /// UTF-16, little-endian.
    Utf16(&'a [u8]),
}

impl RawText<'_> {
    /// The text up to its closing NUL.
    ///
    /// Input: the charset of text in a code page. What is not valid in the
    /// charset becomes U+FFFD. Returns the converted text.
    pub(super) fn decode(self, code_page: Charset) -> String {
        match self {
            RawText::CodePage(bytes) => {
                let end = bytes.iter().position(|&byte| byte == 0).unwrap_or(bytes.len());
                code_page.decode(&bytes[..end]).into_owned()
            }
            RawText::Utf16(bytes) => {
                let units = bytes.as_chunks::<2>().0.iter().map(|pair| u16::from_le_bytes(*pair));
                char::decode_utf16(units.take_while(|&unit| unit != 0))
                    .map(|decoded| decoded.unwrap_or(char::REPLACEMENT_CHARACTER))
                    .collect()
            }
        }
    }
}

/// The charset of a Windows code page.
///
/// Input: the code page's number. Returns `None` for one that is not known
/// or cannot be converted.
pub(super) fn charset_of(code_page: u32) -> Option<Charset> {
    let label = match code_page {
        874 | 1250..=1258 => format!("windows-{code_page}"),
        932 => "shift_jis".to_string(),
        936 => "gbk".to_string(),
        949 | 51949 => "euc-kr".to_string(),
        950 => "big5".to_string(),
        850 | 866 => format!("ibm{code_page}"),
        10000 => "macintosh".to_string(),
        20127 => "us-ascii".to_string(),
        20866 => "koi8-r".to_string(),
        21866 => "koi8-u".to_string(),
        20932 | 51932 => "euc-jp".to_string(),
        28591..=28606 => format!("iso-8859-{}", code_page - 28590),
        50220..=50222 => "iso-2022-jp".to_string(),
        54936 => "gb18030".to_string(),
        65000 => "utf-7".to_string(),
        65001 => "utf-8".to_string(),
        // Code pages are an open-ended set: the caller falls back.
        _ => return None,
    };
    Charset::from_label(label.as_bytes())
}

/// The charset of the first code page that is known.
///
/// Input: the code pages a stream names, the best first. Returns the
/// charset, Western European when none is known.
pub(super) fn first_known(code_pages: &[Option<u32>]) -> Charset {
    code_pages.iter().flatten().find_map(|&code_page| charset_of(code_page)).unwrap_or(DEFAULT_CODE_PAGE)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_is_read_in_its_code_page_up_to_the_nul() {
        let cyrillic = first_known(&[None, Some(1251)]);
        assert_eq!(RawText::CodePage(b"\xd1\xf7\xb8\xf2\0junk").decode(cyrillic), "Счёт");
        assert_eq!(RawText::CodePage(b"\x95\xf1\x8d\x90").decode(first_known(&[Some(932)])), "報告");
        assert_eq!(RawText::CodePage(b"caf\xe9").decode(first_known(&[Some(99_999)])), "café");
        assert_eq!(RawText::Utf16(b"\x21\x04\0\0\x22\x04").decode(cyrillic), "С");
        assert_eq!(RawText::Utf16(b"a\0\0\xd8b\0c").decode(cyrillic), "a\u{FFFD}b");
    }

    /// Every number the table knows names a charset that exists.
    #[test]
    fn known_code_pages_have_a_charset() {
        for code_page in [874, 932, 936, 949, 950, 850, 866, 10000, 20127, 20866, 21866, 20932, 54936, 65000, 65001] {
            assert!(charset_of(code_page).is_some(), "{code_page}");
        }
        assert!((1250..=1258).all(|code_page| charset_of(code_page).is_some()));
        assert_eq!(charset_of(437), None);
    }
}
