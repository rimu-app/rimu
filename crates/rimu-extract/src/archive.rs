//! Search text of a zip attachment: the names of the files inside and the
//! text of those that have an extractor, one level deep.
//!
//! Archives inside an archive are only named. So are PDFs: one archive can
//! hold hundreds of them, each could hold the one PDF parser for half a
//! minute, and an archive has a single answer, which cannot say both "here is
//! text" and "a PDF overran" or "try again later".

use crate::legacy::Sink;
use crate::zipio::{self, Archive, Budget};
use crate::{Extraction, Format, Limits};
use encoding_rs::IBM866;
use std::panic::{catch_unwind, AssertUnwindSafe};

/// The most entries of an archive that are looked at.
const MAX_LISTED: usize = 1000;
/// The most characters of one file name that are kept.
const MAX_NAME_CHARS: usize = 255;
/// The most files whose text is read.
const MAX_READ: usize = 100;
/// The most of those that are documents, which are zips themselves and may
/// each decompress much more than their size.
const MAX_INNER_DOCUMENTS: usize = 20;
/// The input limit of such a document; its decompression is capped at four
/// times this.
const INNER_DOCUMENT_BYTES: usize = 8 * 1024 * 1024;

/// A file inside the archive.
struct Entry {
    /// Its number in the archive.
    index: usize,
    /// Its path.
    name: String,
    /// Its declared size once unpacked.
    size: u64,
}

/// Extract the search text of a zip archive.
///
/// Behavior: all file names come first, taking at most a tenth of the output,
/// then the text of the files. Everything read shares one budget of four
/// times the input limit; a file larger than the input limit, encrypted or
/// broken is named only.
/// Inputs: the archive bytes and limits. Returns the raw text, or `None` if
/// the bytes are not a zip.
pub(crate) fn extract(data: &[u8], limits: &Limits) -> Option<String> {
    let mut archive = zipio::open(data)?;
    let entries = entries(&mut archive);
    let mut sink = Sink::new(limits);
    let mut names_left = limits.max_output_chars / 10;
    for entry in &entries {
        let name: String = entry.name.chars().take(MAX_NAME_CHARS).collect();
        let Some(left) = names_left.checked_sub(name.chars().count() + 1) else { break };
        names_left = left;
        sink.line(&name);
    }
    contents(&mut archive, &entries, limits, &mut sink);
    Some(sink.text)
}

/// The files of an archive, without folders and the resource forks macOS adds.
///
/// Input: the archive. Returns at most [`MAX_LISTED`] entries in order.
fn entries(archive: &mut Archive<'_>) -> Vec<Entry> {
    let mut entries = Vec::new();
    for index in 0..archive.len().min(MAX_LISTED) {
        let Ok(file) = archive.by_index_raw(index) else { continue };
        if file.is_dir() {
            continue;
        }
        let name = entry_name(file.name_raw(), || file.name().ok().map(|name| name.into_owned()));
        let Some(name) = name else { continue };
        if name.starts_with("__MACOSX/") || name == ".DS_Store" || name.ends_with("/.DS_Store") {
            continue;
        }
        entries.push(Entry { index, name, size: file.size() });
    }
    entries
}

/// Decode an entry's name. Many zips do not say their names are UTF-8 though
/// they are (macOS), and Russian ones from Windows use code page 866.
///
/// Inputs: the stored bytes and the zip library's own reading of them. Returns
/// UTF-8 if the bytes are that, else code page 866 if it gives mostly
/// Cyrillic letters, else the library's reading.
fn entry_name(raw: &[u8], fallback: impl FnOnce() -> Option<String>) -> Option<String> {
    if let Ok(name) = std::str::from_utf8(raw) {
        return Some(name.to_owned());
    }
    let (russian, _) = IBM866.decode_without_bom_handling(raw);
    let letters = russian.chars().filter(|c| c.is_alphabetic()).count();
    let cyrillic = russian.chars().filter(|c| ('\u{400}'..='\u{4FF}').contains(c)).count();
    if cyrillic * 2 > letters {
        Some(russian.into_owned())
    } else {
        fallback()
    }
}

/// Append the text of the files that have an extractor.
///
/// Inputs: the archive, its files, the limits and the output, which stops the
/// reading once full.
fn contents(archive: &mut Archive<'_>, entries: &[Entry], limits: &Limits, sink: &mut Sink) {
    let mut budget = Budget::new(limits.max_input_bytes.saturating_mul(4), MAX_READ);
    let mut documents = MAX_INNER_DOCUMENTS;
    for entry in entries {
        if sink.is_full() || budget.is_spent() {
            break;
        }
        let Some(format) = Format::from_extension(&entry.name) else { continue };
        let is_document = match format {
            Format::Docx | Format::Xlsx | Format::Pptx | Format::Odf | Format::IWork => true,
            Format::LegacyOffice | Format::Html | Format::Rtf | Format::Calendar | Format::PlainText => false,
            // Named only: see the module's comment.
            Format::Pdf | Format::Zip => continue,
        };
        if entry.size > limits.max_input_bytes as u64 || (is_document && documents == 0) {
            continue;
        }
        let Some(bytes) = zipio::read_index_within(archive, entry.index, &mut budget) else { continue };
        if bytes.len() > limits.max_input_bytes {
            continue;
        }
        let mut inner = limits.clone();
        if is_document {
            documents -= 1;
            inner.max_input_bytes = inner.max_input_bytes.min(INNER_DOCUMENT_BYTES);
        }
        // A file that makes its parser panic must not cost the others their text.
        let found = catch_unwind(AssertUnwindSafe(|| format.extract(&bytes, Some(&entry.name), &inner)));
        match found {
            Ok(Extraction::Text(text)) => sink.line(&text),
            // No PDF is read here, so there is nothing to try again.
            Ok(Extraction::NoText | Extraction::Locked | Extraction::TimedOut | Extraction::Busy) | Err(_) => {}
        }
    }
}
