//! Attachment text extraction for Rimu.
//!
//! Pure functions that turn attachment bytes into searchable plain text. All
//! third-party parsing is wrapped so that corrupt input yields `None` instead
//! of a panic. See the crate README for the supported formats.

mod html;
mod odf;
mod ooxml;
mod pdf;
mod rtf;
mod text;
mod zipio;

pub use html::{decode_entities, html_to_text};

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

/// The closed set of attachment formats that have an extractor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Format {
    Pdf,
    Docx,
    Xlsx,
    Pptx,
    Odf,
    Html,
    Rtf,
    Calendar,
    PlainText,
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
        Self::from_mime(&mime).or_else(|| filename.and_then(Self::from_extension))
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
            "html" | "htm" | "xhtml" => Self::Html,
            "ics" | "ical" | "ifb" => Self::Calendar,
            "rtf" => Self::Rtf,
            "txt" | "text" | "log" | "csv" | "tsv" | "md" | "markdown" | "json" => Self::PlainText,
            _ => return None,
        })
    }

    /// Run the extractor for this format.
    ///
    /// Inputs: the attachment bytes and limits. Returns the raw (not yet
    /// normalized) text, or `None` if extraction failed.
    fn extract(self, data: &[u8], limits: &Limits) -> Option<String> {
        match self {
            Self::Pdf => pdf::extract_pdf(data),
            Self::Docx => ooxml::extract_docx(data, limits),
            Self::Xlsx => ooxml::extract_xlsx(data, limits),
            Self::Pptx => ooxml::extract_pptx(data, limits),
            Self::Odf => odf::extract_odf(data, limits),
            Self::Html => Some(html::extract_html(data)),
            Self::Rtf => Some(rtf::extract_rtf(data)),
            Self::Calendar => Some(text::extract_ics(data)),
            Self::PlainText => Some(text::extract_plain(data)),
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
/// that timed out is still being parsed.
pub fn extract_text(data: &[u8], mime: &str, filename: Option<&str>, limits: &Limits) -> Option<String> {
    if data.len() > limits.max_input_bytes {
        return None;
    }
    let format = Format::detect(mime, filename)?;
    let raw = catch_unwind(AssertUnwindSafe(|| format.extract(data, limits))).ok().flatten()?;
    let cleaned = text::truncate_chars(text::normalize(&raw), limits.max_output_chars);
    let cleaned = cleaned.trim_end().to_owned();
    (!cleaned.is_empty()).then_some(cleaned)
}
