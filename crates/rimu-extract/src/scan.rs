//! Which attachments may be scans: files whose text only shows once it is
//! recognized in the picture.
//!
//! The recognition itself is not done here (on the Mac the app does it with
//! the system's Vision). These are the rules that keep it to files worth
//! the time: pictures that are large enough to be a page and PDFs without a
//! text layer, not logos, icons and tracking pixels.

use crate::picture::picture_header;
use crate::text::{normalize, truncate_chars};
use crate::Format;

/// The fewest bytes a picture with readable text has. Logos and icons are
/// mostly smaller; a black and white fax page is two to four times as large.
pub const MIN_PICTURE_BYTES: u64 = 10 * 1024;
/// The most bytes a file may have, the same as `Limits::max_input_bytes`.
pub const MAX_SCAN_BYTES: u64 = 30 * 1024 * 1024;
/// The fewest pixels along the shorter side of a picture worth reading.
const MIN_SIDE: u32 = 200;
/// The fewest pixels of a picture worth reading, about 500 by 500.
const MIN_PIXELS: u64 = 250_000;
/// The most pixels: an A3 page at 600 dpi has 70 million. A small file can
/// claim any size, and opening it would take the memory it claims.
const MAX_PIXELS: u64 = 100_000_000;
/// The fewest letters, counted once per different word, that make a PDF's
/// text a real one (see [`has_little_text`]).
const MIN_TEXT_LETTERS: usize = 60;
/// How far into a file its PDF header may start.
const PDF_HEADER_WITHIN: usize = 1024;

/// The two kinds of files text is recognized in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScanKind {
    /// A picture: a photo, a scanned page, a screenshot.
    Picture,
    /// A PDF, which may be made of pictures of pages.
    Pdf,
}

/// The kind of scan an attachment may be, by what the message calls it.
///
/// Inputs: the MIME type (any case, parameters allowed) and the file name,
/// which decides when the type says nothing (`application/octet-stream`).
/// Returns `None` for a file text is never recognized in.
pub fn scan_kind(mime: &str, filename: Option<&str>) -> Option<ScanKind> {
    let format = Format::detect(mime, filename);
    if format == Some(Format::Pdf) {
        return Some(ScanKind::Pdf);
    }
    let mime = mime.split(';').next().unwrap_or("").trim().to_ascii_lowercase();
    let is_picture = match mime.as_str() {
        "image/jpeg" | "image/jpg" | "image/pjpeg" | "image/png" | "image/x-png" | "image/gif" | "image/webp"
        | "image/tiff" | "image/tif" | "image/x-tiff" | "image/heic" | "image/heif" | "image/bmp" | "image/x-bmp"
        | "image/x-ms-bmp" => true,
        // MIME types are open-ended: any other one that is not about
        // pictures, sound, video or text leaves it to the name.
        other => {
            format.is_none()
                && !["image/", "audio/", "video/", "text/"].iter().any(|family| other.starts_with(family))
                && filename.is_some_and(has_picture_extension)
        }
    };
    is_picture.then_some(ScanKind::Picture)
}

/// Whether a file name ends like a picture's. Input: the name, in any case.
fn has_picture_extension(filename: &str) -> bool {
    filename.rsplit_once('.').is_some_and(|(_, extension)| {
        ["jpg", "jpeg", "png", "gif", "webp", "tif", "tiff", "heic", "heif", "bmp"]
            .iter()
            .any(|known| extension.eq_ignore_ascii_case(known))
    })
}

/// Whether a file's size alone allows it to be a scan.
///
/// Inputs: the kind and the size in bytes. Returns false for a picture too
/// small to hold readable text and for a file too large to hand around.
pub fn scan_size_fits(kind: ScanKind, bytes: u64) -> bool {
    let least = match kind {
        ScanKind::Picture => MIN_PICTURE_BYTES,
        ScanKind::Pdf => 1,
    };
    (least..=MAX_SCAN_BYTES).contains(&bytes)
}

/// The type of a file worth recognizing text in, by its content.
///
/// Inputs: the kind it is said to be and its bytes. Returns its MIME type,
/// or `None` for a file that is something else or damaged, and for a picture
/// with too few pixels for text or too many to open safely.
pub fn scan_type(kind: ScanKind, data: &[u8]) -> Option<&'static str> {
    match kind {
        ScanKind::Pdf => {
            let head = &data[..data.len().min(PDF_HEADER_WITHIN)];
            head.windows(5).any(|bytes| bytes == b"%PDF-").then_some("application/pdf")
        }
        ScanKind::Picture => {
            let header = picture_header(data)?;
            let pixels = u64::from(header.width) * u64::from(header.height);
            let readable = header.width.min(header.height) >= MIN_SIDE && (MIN_PIXELS..=MAX_PIXELS).contains(&pixels);
            readable.then_some(header.mime)
        }
    }
}

/// Whether a PDF's text is so little that its pages may still be pictures.
///
/// Scanners add a line of their own to every page ("Scanned with ...",
/// "Page 3 of 10"), so each different word counts once, by its length, and
/// a number not at all. Input: the extracted text. Returns true below
/// 60 letters, which a page of real text always has.
pub fn has_little_text(text: &str) -> bool {
    let mut seen = std::collections::HashSet::new();
    let mut letters = 0;
    for word in text.split(|c: char| !c.is_alphanumeric()).filter(|word| word.chars().any(char::is_alphabetic)) {
        if seen.insert(word) {
            letters += word.chars().count();
            if letters >= MIN_TEXT_LETTERS {
                return false;
            }
        }
    }
    true
}

/// Tidy text from a recognizer the way extracted text is.
///
/// Inputs: the text and the most characters to keep. White space is
/// collapsed as in extracted text. Returns `None` when nothing is left.
pub fn tidy_text(text: &str, max_chars: usize) -> Option<String> {
    let tidied = truncate_chars(normalize(text), max_chars).trim_end().to_owned();
    (!tidied.is_empty()).then_some(tidied)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The header of a PNG of a size. Inputs: width and height.
    fn png(width: u32, height: u32) -> Vec<u8> {
        [&b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR"[..], &width.to_be_bytes(), &height.to_be_bytes()].concat()
    }

    #[test]
    fn pictures_and_pdfs_are_told_by_type_then_by_name() {
        use ScanKind::{Pdf, Picture};
        for (mime, name, kind) in [
            ("image/jpeg", None, Some(Picture)),
            ("IMAGE/PNG; name=x", Some("a.pdf"), Some(Picture)),
            ("image/heic", Some("IMG_1.HEIC"), Some(Picture)),
            ("application/octet-stream", Some("scan.TIF"), Some(Picture)),
            ("application/pdf", Some("scan.jpg"), Some(Pdf)),
            ("application/octet-stream", Some("scan.pdf"), Some(Pdf)),
            ("image/svg+xml", Some("logo.svg"), None),
            ("image/svg+xml", Some("logo.png"), None),
            ("text/plain", Some("notes.png"), None),
            ("application/msword", Some("letter.png"), None),
            ("application/octet-stream", Some("data.bin"), None),
            ("application/octet-stream", None, None),
        ] {
            assert_eq!(scan_kind(mime, name), kind, "{mime} {name:?}");
        }
    }

    #[test]
    fn only_files_of_a_useful_size_fit() {
        assert!(!scan_size_fits(ScanKind::Picture, MIN_PICTURE_BYTES - 1));
        assert!(scan_size_fits(ScanKind::Picture, MIN_PICTURE_BYTES));
        assert!(scan_size_fits(ScanKind::Pdf, 900));
        assert!(!scan_size_fits(ScanKind::Pdf, 0));
        for kind in [ScanKind::Picture, ScanKind::Pdf] {
            assert!(scan_size_fits(kind, MAX_SCAN_BYTES) && !scan_size_fits(kind, MAX_SCAN_BYTES + 1));
        }
        assert_eq!(MAX_SCAN_BYTES, crate::Limits::default().max_input_bytes as u64);
    }

    #[test]
    fn small_and_enormous_pictures_are_left_out() {
        let kind = ScanKind::Picture;
        assert_eq!(scan_type(kind, &png(1240, 1754)), Some("image/png"));
        assert_eq!(scan_type(kind, &png(300, 1200)), Some("image/png"), "a receipt");
        assert_eq!(scan_type(kind, &png(320, 200)), None, "a logo");
        assert_eq!(scan_type(kind, &png(3000, 120)), None, "a banner");
        assert_eq!(scan_type(kind, &png(60_000, 60_000)), None, "a trap");
        assert_eq!(scan_type(kind, b"%PDF-1.4"), None);
    }

    #[test]
    fn a_pdf_is_told_by_its_header() {
        assert_eq!(scan_type(ScanKind::Pdf, b"\r\n%PDF-1.4\n"), Some("application/pdf"));
        assert_eq!(scan_type(ScanKind::Pdf, &png(1240, 1754)), None);
        assert_eq!(scan_type(ScanKind::Pdf, b""), None);
    }

    #[test]
    fn page_marks_of_a_scanner_are_little_text() {
        assert!(has_little_text(""));
        let marks: String = (1..200).map(|n| format!("Scanned with CamScanner\nPage {n} of 200\n")).collect();
        assert!(has_little_text(&marks));
        assert!(!has_little_text(
            "Dear Anna, please find the signed contract for the studio in Tbilisi attached. Regards"
        ));
        assert!(!has_little_text(&"契約書の内容を確認してください".repeat(5)));
    }

    #[test]
    fn recognized_text_is_tidied_and_cut() {
        assert_eq!(tidy_text(" Total \t 42 \r\n\r\n\r\n EUR ", 100).as_deref(), Some("Total 42\n\nEUR"));
        assert_eq!(tidy_text("жжжж", 2).as_deref(), Some("жж"));
        assert_eq!(tidy_text(" \n ", 10), None);
    }
}
