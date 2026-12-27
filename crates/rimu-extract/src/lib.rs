//! Attachment text extraction for Rimu.
//!
//! Pure functions that turn attachment bytes into searchable plain text. All
//! third-party parsing is wrapped so that corrupt input yields `None` instead
//! of a panic. See the crate README for the supported formats.

mod archive;
mod cfb;
mod doc;
mod html;
mod iwa;
mod iwork;
mod legacy;
mod meta_charset;
mod odf;
mod ooxml;
mod pdf;
mod picture;
mod ppt;
mod rtf;
mod scan;
mod snappy;
mod text;
mod xls;
mod zipio;

pub use html::{decode_entities, html_to_text};
pub use meta_charset::decode_by_meta_charset;
pub use pdf::parser_busy as pdf_parser_busy;
pub use scan::{
    has_little_text, scan_kind, scan_size_fits, scan_type, tidy_text, ScanKind, MAX_SCAN_BYTES, MIN_PICTURE_BYTES,
};

use std::panic::{catch_unwind, AssertUnwindSafe};

/// Limits applied to extraction.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Limits {
    /// Attachments larger than this many bytes are skipped.
    pub max_input_bytes: usize,
    /// Extracted text is truncated to this many characters.
    pub max_output_chars: usize,
}

impl Default for Limits {
    /// 30 MiB of input and 200,000 characters of output.
    fn default() -> Self {
        Self { max_input_bytes: 30 * 1024 * 1024, max_output_chars: 200_000 }
    }
}

/// What [`extract_attachment`] made of an attachment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Extraction {
    /// The attachment's text, normalized, truncated and not empty.
    Text(String),
    /// No text, for good: the format is unsupported, the input too large,
    /// the file corrupt or empty (an encrypted one too, unless it is a PDF).
    NoText,
    /// A PDF that opens only with a password. Final, and there is no use in
    /// looking for text in its pages either.
    Locked,
    /// A PDF whose parse overran its time and was abandoned. Final as well:
    /// trying the same file again would only tie up the parser again.
    TimedOut,
    /// A PDF that was not parsed because the parser is still busy with an
    /// earlier file that overran. Not a verdict on this file: try it again
    /// once [`pdf_parser_busy`] is false.
    Busy,
}

/// The closed set of attachment formats that have an extractor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Format {
    Pdf,
    Docx,
    Xlsx,
    Pptx,
    Odf,
    /// `.doc`, `.xls` and `.ppt`: which one is told by the content.
    LegacyOffice,
    /// Pages, Numbers and Keynote.
    IWork,
    Html,
    Rtf,
    Calendar,
    PlainText,
    /// A zip archive that is no document: its names and what is inside.
    Zip,
}

impl Format {
    /// Decide the format from the MIME type and/or file extension.
    ///
    /// Behavior: image/audio/video types are never supported. Otherwise the
    /// MIME type decides when it is recognized; unrecognized or generic types
    /// (such as `application/octet-stream` or `application/zip`) fall back to
    /// the file extension.
    /// Inputs: the MIME type (any case, parameters allowed) and optional file name.
    /// Returns the format, or `None` if unsupported.
    fn detect(mime: &str, filename: Option<&str>) -> Option<Self> {
        let mime = mime.split(';').next().unwrap_or("").trim().to_ascii_lowercase();
        if ["image/", "audio/", "video/"].iter().any(|p| mime.starts_with(p)) {
            return None;
        }
        let by_name = || filename.and_then(Self::from_extension);
        if matches!(
            mime.as_str(),
            "application/zip" | "application/x-zip" | "application/x-zip-compressed" | "multipart/x-zip"
        ) {
            // Documents are zips too and are often sent as such: the name decides first.
            return by_name().or(Some(Self::Zip));
        }
        Self::from_mime(&mime).or_else(by_name)
    }

    /// Map a normalized MIME type to a format.
    ///
    /// Inputs: a lower-cased MIME type without parameters. Returns the format if recognized.
    fn from_mime(mime: &str) -> Option<Self> {
        // The MIME domain is open-ended, so the final arm is a deliberate fallback.
        Some(match mime {
            "application/pdf" | "application/x-pdf" => Self::Pdf,
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => Self::Docx,
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" => Self::Xlsx,
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" => Self::Pptx,
            "application/vnd.oasis.opendocument.text"
            | "application/vnd.oasis.opendocument.spreadsheet"
            | "application/vnd.oasis.opendocument.presentation" => Self::Odf,
            "application/msword"
            | "application/vnd.ms-excel"
            | "application/x-msexcel"
            | "application/vnd.ms-powerpoint"
            | "application/x-mspowerpoint" => Self::LegacyOffice,
            "application/vnd.apple.pages"
            | "application/vnd.apple.numbers"
            | "application/vnd.apple.keynote"
            | "application/x-iwork-pages-sffpages"
            | "application/x-iwork-numbers-sffnumbers"
            | "application/x-iwork-keynote-sffkey" => Self::IWork,
            "text/html" | "application/xhtml+xml" => Self::Html,
            "text/calendar" => Self::Calendar,
            "application/rtf" | "text/rtf" | "text/richtext" => Self::Rtf,
            "application/json" | "text/plain" | "text/csv" | "text/markdown" => Self::PlainText,
            other if other.starts_with("text/") || other.ends_with("+json") => Self::PlainText,
            _ => return None,
        })
    }

    /// Map a file name's extension to a format.
    ///
    /// Inputs: a file name (any case). Returns the format if the extension is recognized.
    fn from_extension(filename: &str) -> Option<Self> {
        let (_, ext) = filename.rsplit_once('.')?;
        // The extension domain is open-ended, so the final arm is a deliberate fallback.
        Some(match ext.to_ascii_lowercase().as_str() {
            "pdf" => Self::Pdf,
            "docx" | "docm" => Self::Docx,
            "xlsx" | "xlsm" => Self::Xlsx,
            "pptx" | "pptm" => Self::Pptx,
            "odt" | "ods" | "odp" | "ott" | "ots" | "otp" => Self::Odf,
            "doc" | "dot" | "xls" | "xlt" | "ppt" | "pps" | "pot" => Self::LegacyOffice,
            "pages" | "numbers" | "key" => Self::IWork,
            "zip" => Self::Zip,
            "html" | "htm" | "xhtml" => Self::Html,
            "ics" | "ical" | "ifb" => Self::Calendar,
            "rtf" => Self::Rtf,
            "txt" | "text" | "log" | "csv" | "tsv" | "md" | "markdown" | "json" => Self::PlainText,
            _ => return None,
        })
    }

    /// Run the extractor for this format.
    ///
    /// Inputs: the attachment bytes, file name and limits. Returns the raw (not yet
    /// normalized) text as [`Extraction::Text`], [`Extraction::NoText`] if
    /// extraction failed, or for a PDF also `Locked`, `TimedOut` or `Busy`.
    fn extract(self, data: &[u8], filename: Option<&str>, limits: &Limits) -> Extraction {
        let found = |text: Option<String>| text.map_or(Extraction::NoText, Extraction::Text);
        match self {
            Self::Pdf => pdf::extract_pdf(data),
            Self::Docx => found(ooxml::extract_docx(data, limits)),
            Self::Xlsx => found(ooxml::extract_xlsx(data, limits)),
            Self::Pptx => found(ooxml::extract_pptx(data, limits)),
            Self::Odf => found(odf::extract_odf(data, limits)),
            Self::LegacyOffice if data.starts_with(&cfb::MAGIC) => found(legacy::extract(data, limits)),
            Self::LegacyOffice => Self::extract_mislabelled(data, filename, limits),
            Self::IWork => found(iwork::extract(data, limits)),
            Self::Zip => found(archive::extract(data, limits)),
            Self::Html => Extraction::Text(html::extract_html(data)),
            Self::Rtf => Extraction::Text(rtf::extract_rtf(data)),
            Self::Calendar => Extraction::Text(text::extract_ics(data)),
            Self::PlainText => Extraction::Text(text::extract_plain(data)),
        }
    }

    /// Read a file called a legacy Office document that is not a compound
    /// file: often RTF saved as `.doc`, or a type some senders misuse (a
    /// `.csv` sent as `application/vnd.ms-excel`).
    ///
    /// Inputs: the bytes, the file name and limits. Returns what the RTF
    /// reader or the extractor of the name's extension makes of it, or
    /// [`Extraction::NoText`].
    fn extract_mislabelled(data: &[u8], filename: Option<&str>, limits: &Limits) -> Extraction {
        if data.starts_with(b"{\\rtf") {
            return Self::Rtf.extract(data, filename, limits);
        }
        match filename.and_then(Self::from_extension) {
            Some(Self::LegacyOffice) | None => Extraction::NoText,
            Some(other) => other.extract(data, filename, limits),
        }
    }
}

/// Report whether [`extract_text`] has an extractor for this attachment.
///
/// Inputs: the MIME type (case-insensitive; `application/octet-stream` falls
/// back to the extension) and the optional file name.
/// Returns `true` if the attachment can be extracted.
pub fn is_supported(mime: &str, filename: Option<&str>) -> bool {
    Format::detect(mime, filename).is_some()
}

/// Extract plain text from an attachment.
///
/// Behavior: never panics; third-party parsers run under `catch_unwind`.
/// Output is whitespace-normalized (at most one blank line in a row) and
/// truncated to `limits.max_output_chars` on a char boundary.
/// Inputs: the attachment bytes, its MIME type, optional file name and limits.
/// Returns `None` if the format is unsupported, the input exceeds
/// `limits.max_input_bytes`, the file is encrypted or corrupt, the text is
/// empty after trimming, or (PDF only) the parse timed out or an earlier PDF
/// that timed out is still being parsed. [`extract_attachment`] tells these
/// apart.
pub fn extract_text(data: &[u8], mime: &str, filename: Option<&str>, limits: &Limits) -> Option<String> {
    match extract_attachment(data, mime, filename, limits) {
        Extraction::Text(text) => Some(text),
        Extraction::NoText | Extraction::Locked | Extraction::TimedOut | Extraction::Busy => None,
    }
}

/// Extract plain text from an attachment, saying why there is none.
///
/// Behavior: as [`extract_text`]. Inputs: the attachment bytes, its MIME
/// type, optional file name and limits. Returns the text, or
/// [`Extraction::NoText`] for every case [`extract_text`] lists except three
/// PDF ones: [`Extraction::Locked`] when it needs a password (final),
/// [`Extraction::TimedOut`] when this file's parse overran (final)
/// and [`Extraction::Busy`] when the parser was still busy with an earlier
/// file that overran (try again later).
pub fn extract_attachment(data: &[u8], mime: &str, filename: Option<&str>, limits: &Limits) -> Extraction {
    if data.len() > limits.max_input_bytes {
        return Extraction::NoText;
    }
    let Some(format) = Format::detect(mime, filename) else { return Extraction::NoText };
    let raw = match catch_unwind(AssertUnwindSafe(|| format.extract(data, filename, limits))) {
        Ok(Extraction::Text(raw)) => raw,
        Ok(other @ (Extraction::NoText | Extraction::Locked | Extraction::TimedOut | Extraction::Busy)) => {
            return other;
        }
        Err(_) => return Extraction::NoText,
    };
    let cleaned = text::truncate_chars(text::normalize(&raw), limits.max_output_chars);
    let cleaned = cleaned.trim_end().to_owned();
    if cleaned.is_empty() {
        Extraction::NoText
    } else {
        Extraction::Text(cleaned)
    }
}
