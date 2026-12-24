//! Text extraction for the legacy Office formats (`.doc`, `.xls`, `.ppt`),
//! all of them compound files.
//!
//! Which of the three a file is follows from the streams it holds, not from
//! its name, so a mislabelled file is still read.

use crate::cfb::CompoundFile;
use crate::{doc, ppt, xls, Limits};

/// Gathers the text of one document, up to a budget.
pub(crate) struct Sink {
    /// The text so far.
    pub(crate) text: String,
    /// Characters that may still be taken in, kept or not, which bounds the
    /// work a file can cause by pointing at the same bytes again and again.
    left: usize,
}

impl Sink {
    /// An empty sink.
    ///
    /// Input: the limits. Returns a sink that takes four times the output
    /// limit, as normalizing still drops some of it.
    pub(crate) fn new(limits: &Limits) -> Self {
        Self { text: String::new(), left: limits.max_output_chars.saturating_mul(4) }
    }

    /// Whether nothing more is taken.
    ///
    /// Returns `true` once the budget is used up.
    pub(crate) fn is_full(&self) -> bool {
        self.left == 0
    }

    /// Charge one character to the budget without keeping it.
    ///
    /// Returns whether the budget still had room.
    pub(crate) fn take(&mut self) -> bool {
        let room = self.left > 0;
        self.left = self.left.saturating_sub(1);
        room
    }

    /// Append one character of document text.
    ///
    /// Behavior: the paragraph and line marks of Office become line breaks,
    /// other control characters and object placeholders a space.
    /// Input: the character.
    pub(crate) fn push(&mut self, c: char) {
        if !self.take() {
            return;
        }
        self.text.push(match c {
            '\r' | '\n' | '\u{0B}' | '\u{0C}' => '\n',
            '\t' => '\t',
            '\u{FFFC}' => ' ',
            other if other.is_control() => ' ',
            other => other,
        });
    }

    /// Append a piece of text and end its line.
    ///
    /// Input: the text.
    pub(crate) fn line(&mut self, text: &str) {
        text.chars().for_each(|c| self.push(c));
        self.push('\n');
    }
}

/// Extract the text of a legacy Office document.
///
/// Inputs: the file bytes and limits. Returns the raw text, or `None` if the
/// file is not a readable compound file, holds none of the three documents,
/// or is encrypted.
pub(crate) fn extract(data: &[u8], limits: &Limits) -> Option<String> {
    let file = CompoundFile::open(data)?;
    let mut sink = Sink::new(limits);
    if let Some(stream) = file.stream("WordDocument") {
        doc::read(&file, &stream, &mut sink)?;
    } else if let Some(stream) = file.stream("Workbook").or_else(|| file.stream("Book")) {
        xls::read(&stream, &mut sink)?;
    } else {
        ppt::read(&file, &file.stream("PowerPoint Document")?, &mut sink)?;
    }
    Some(sink.text)
}
