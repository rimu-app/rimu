//! The charset an HTML document names in its own `<meta>` tag.

use encoding_rs::{Encoding, ISO_2022_JP, REPLACEMENT, UTF_16BE, UTF_16LE, UTF_8, X_USER_DEFINED};

/// How many bytes at the start of a document are searched for the tag.
/// Browsers look at the first 1024; mail programs write longer heads.
const SEARCHED_BYTES: usize = 8 * 1024;

/// The byte that starts a charset switch in ISO-2022-JP.
const ESCAPE: u8 = 0x1B;

/// Decode an HTML document by the charset its `<meta>` tag names.
///
/// Input: the document's bytes, for which nothing outside it declares a
/// charset. Returns the text, or `None` when the tag is missing, names an
/// unknown charset, UTF-8 or one that a document able to say so in plain
/// letters cannot be in (UTF-16), or is not needed: text that is valid
/// UTF-8 was converted on its way and kept the old tag, and plain ASCII is
/// the same in every charset but ISO-2022-JP.
pub fn decode_by_meta_charset(html: &[u8]) -> Option<String> {
    let encoding = Encoding::for_label(meta_label(html)?)?;
    if [UTF_8, UTF_16BE, UTF_16LE, REPLACEMENT, X_USER_DEFINED].contains(&encoding) {
        return None;
    }
    let needed = if html.is_ascii() {
        encoding == ISO_2022_JP && html.contains(&ESCAPE)
    } else {
        std::str::from_utf8(html).is_err()
    };
    needed.then(|| encoding.decode_without_bom_handling(html).0.into_owned())
}

/// The charset name in the first `<meta>` tag that has one.
///
/// Input: the document's bytes, of which the first [`SEARCHED_BYTES`] are
/// searched. Both `<meta charset="...">` and `<meta http-equiv=...
/// content="text/html; charset=...">` are understood, in any letter case.
/// Returns the name as written, or `None`.
fn meta_label(html: &[u8]) -> Option<&[u8]> {
    let head = &html[..html.len().min(SEARCHED_BYTES)];
    let mut rest = head;
    while let Some(start) = find_ignoring_case(rest, b"<meta") {
        let tag = &rest[start + b"<meta".len()..];
        let end = tag.iter().position(|&byte| byte == b'>').unwrap_or(tag.len());
        if let Some(label) = charset_value(&tag[..end]) {
            return Some(label);
        }
        rest = &tag[end..];
    }
    None
}

/// The value after `charset=` in a tag.
///
/// Input: the tag's bytes. Returns the value without quotes and spaces, or
/// `None` when there is none.
fn charset_value(tag: &[u8]) -> Option<&[u8]> {
    let after = &tag[find_ignoring_case(tag, b"charset")? + b"charset".len()..];
    let value = after.trim_ascii_start().strip_prefix(b"=")?.trim_ascii_start();
    let value = value.strip_prefix(b"\"").or_else(|| value.strip_prefix(b"'")).unwrap_or(value).trim_ascii_start();
    let end = value
        .iter()
        .position(|byte| byte.is_ascii_whitespace() || matches!(byte, b'"' | b'\'' | b';' | b'/'))
        .unwrap_or(value.len());
    (end > 0).then_some(&value[..end])
}

/// Find ASCII text in bytes without regard to letter case.
///
/// Inputs: the bytes and the text to find. Returns the offset of the first
/// match.
fn find_ignoring_case(bytes: &[u8], wanted: &[u8]) -> Option<usize> {
    bytes.windows(wanted.len()).position(|window| window.eq_ignore_ascii_case(wanted))
}

#[cfg(test)]
mod tests {
    use encoding_rs::{EUC_KR, GBK, SHIFT_JIS, WINDOWS_1251};

    use super::*;

    /// A document in a charset, naming it in its `<meta>` tag.
    ///
    /// Inputs: the encoding, the tag and the body text. Returns the bytes.
    fn document(encoding: &'static Encoding, meta: &str, text: &str) -> Vec<u8> {
        let html = format!("<html><head><META name=\"x\">{meta}</head><body>{text}</body></html>");
        encoding.encode(&html).0.into_owned()
    }

    #[test]
    fn a_document_is_read_in_the_charset_it_names() {
        for (encoding, meta, text) in [
            (GBK, "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=gb2312\">", "您好，请查收"),
            (SHIFT_JIS, "<META CHARSET='Shift_JIS'/>", "見積書を添付します"),
            (EUC_KR, "<meta charset=euc-kr>", "견적서를 첨부합니다"),
            (ISO_2022_JP, "<meta charset = \"iso-2022-jp\">", "見積書を添付します"),
            (WINDOWS_1251, "<meta charset=\"windows-1251\">", "Счёт во вложении"),
        ] {
            let decoded = decode_by_meta_charset(&document(encoding, meta, text));
            assert!(decoded.is_some_and(|html| html.contains(text)), "{meta}");
        }
    }

    #[test]
    fn a_tag_that_is_missing_wrong_or_not_needed_is_not_followed() {
        let gbk = "<meta charset=gbk>";
        assert_eq!(decode_by_meta_charset(&document(UTF_8, gbk, "您好")), None, "converted, the tag was kept");
        assert_eq!(decode_by_meta_charset(&document(GBK, gbk, "hello")), None);
        for meta in ["", "<meta charset=>", "<meta charset", "<meta charset=nonsense>", "<meta charset=utf-16le>"] {
            assert_eq!(decode_by_meta_charset(&document(GBK, meta, "您好")), None, "{meta}");
        }
    }
}
