//! Text in scans across the bridge: the app recognizes, the core does the
//! rest.
//!
//! The app implements [`TextRecognizer`] with the system's text recognition
//! and calls [`Rimu::recognize_scans_step`] from a background loop, next to
//! the one for [`Rimu::embed_step`]. The core chooses the files, stores the
//! text and puts it into the search. See "Text in scans" in
//! `docs/architecture.md`.

use rimu_core::RecognizeStep;

use crate::{Result, Rimu};

/// What a file for the recognizer is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ScannedFileKind {
    /// A picture. A TIFF may have several pages.
    Picture,
    /// A PDF whose pages have no text, or next to none, of their own.
    Pdf,
}

/// A file for the recognizer: an attachment, as a stranger sent it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ScannedFile {
    /// Whether it is a picture or a PDF.
    pub kind: ScannedFileKind,
    /// Its MIME type, told by its content and not by what the message says:
    /// `application/pdf`, `image/jpeg`, `image/png`, `image/gif`,
    /// `image/webp`, `image/bmp`, `image/tiff` or `image/heic`.
    pub mime: String,
    /// The bytes, at most 30 MiB. Only the file's header was looked at: the
    /// rest may be damaged. A picture claims 250,000 to 100 million pixels,
    /// so open it scaled down (`CGImageSourceCreateThumbnailAtIndex`) rather
    /// than whole.
    pub data: Vec<u8>,
    /// How many pages to read, from the first on.
    pub max_pages: u32,
    /// How many characters the core keeps; reading can stop there.
    pub max_characters: u32,
}

/// The recognizer's answer.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RecognizedText {
    /// The text, in reading order, lines and pages separated by line
    /// breaks. Text without a letter or digit counts as `NothingFound`.
    Text {
        /// The text.
        text: String,
    },
    /// The file was read and has no text. Final.
    NothingFound,
    /// This file could not be read (it does not open, or the recognition
    /// gave an error). It is tried once more, after everything else that
    /// waits, and then given up.
    Failed,
    /// Recognizing has to stop now, whatever the file: the app quits, or the
    /// Mac should save power. The attempt does not count, the step ends and
    /// this file is the first one next time. Never answer a problem with the
    /// file this way: it would come back for ever and hold up the others.
    TryAgain,
}

/// Recognizes the text in a file. Implemented by the app.
#[uniffi::export(callback_interface)]
pub trait TextRecognizer: Send + Sync {
    /// Read the text of one file.
    ///
    /// Called on the thread that called [`Rimu::recognize_scans_step`], for
    /// one file at a time; it blocks until the text is there. The core holds
    /// no lock meanwhile, so any other call of [`Rimu`] may run, also from
    /// here. Input: the file. Returns the answer. It should answer in the
    /// end: the core has no time limit. If the app ends before the answer,
    /// that counts like [`RecognizedText::Failed`].
    fn recognize_text(&self, file: ScannedFile) -> RecognizedText;
}

/// What a step did and what is left.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ScanProgress {
    /// Attachments this step looked at, most of which may be no scans. Zero
    /// means nothing can be done now, even if some still wait.
    pub looked_at: u64,
    /// Files the recognizer read, with or without finding text.
    pub recognized: u64,
    /// Attachments still waiting.
    pub remaining: u64,
    /// Whether the recognizer answered `TryAgain`.
    pub interrupted: bool,
}

/// Hands the core's calls to the app's recognizer.
struct Bridge(Box<dyn TextRecognizer>);

impl rimu_core::TextRecognizer for Bridge {
    fn recognize(&self, file: rimu_core::ScannedFile) -> rimu_core::RecognizedText {
        let kind = match file.kind {
            rimu_core::ScanKind::Picture => ScannedFileKind::Picture,
            rimu_core::ScanKind::Pdf => ScannedFileKind::Pdf,
        };
        let file = ScannedFile {
            kind,
            mime: file.mime.to_string(),
            data: file.data,
            max_pages: file.max_pages,
            max_characters: file.max_characters,
        };
        match self.0.recognize_text(file) {
            RecognizedText::Text { text } => rimu_core::RecognizedText::Text(text),
            RecognizedText::NothingFound => rimu_core::RecognizedText::NothingFound,
            RecognizedText::Failed => rimu_core::RecognizedText::Failed,
            RecognizedText::TryAgain => rimu_core::RecognizedText::TryAgain,
        }
    }
}

impl From<RecognizeStep> for ScanProgress {
    /// The step's numbers for the app.
    fn from(step: RecognizeStep) -> Self {
        Self {
            looked_at: step.looked_at,
            recognized: step.recognized,
            remaining: step.remaining,
            interrupted: step.interrupted,
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Recognize the text in a few attachments that may be scans, newest
    /// mail first, and make it searchable.
    ///
    /// Inputs: the recognizer and the most files to work on in this call; 1
    /// lets the caller look around between files, 0 only counts what waits.
    /// Call it from a low-priority background thread, never the main
    /// thread: it blocks for as long as the recognizer does, and a PDF from
    /// before this version is parsed first, which can take up to 30 seconds.
    /// Call it again at once while `looked_at` is above zero. At zero there
    /// is nothing to do now: look again after new mail was indexed, or after
    /// a while. After `interrupted`, call it when recognizing is possible
    /// again.
    ///
    /// Each file is settled in the store before the next is taken, so the
    /// work goes on where it stopped after a restart, and a file that ends
    /// the app during its recognition is tried only once more, after all
    /// others. A file attached to several messages is recognized once. A
    /// second call while one is running does nothing and returns the count.
    /// Returns what was done, or a storage error.
    pub fn recognize_scans_step(&self, recognizer: Box<dyn TextRecognizer>, max_files: u32) -> Result<ScanProgress> {
        Ok(self.core.recognize_step(&Bridge(recognizer), max_files as usize)?.into())
    }

    /// How many attachments wait for [`Rimu::recognize_scans_step`].
    ///
    /// An upper bound of the files to recognize: many turn out not to be
    /// scans when their turn comes. Mail that is only in Trash or Spam is
    /// not counted. Returns the number.
    pub fn waiting_scans(&self) -> Result<u64> {
        Ok(self.core.waiting_scans()?)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// A recognizer that gives prepared answers, the last one first.
    struct Answers {
        /// The answers left.
        left: Mutex<Vec<RecognizedText>>,
        /// The files it was given, without their bytes.
        given: Arc<Mutex<Vec<ScannedFile>>>,
    }

    impl TextRecognizer for Answers {
        fn recognize_text(&self, file: ScannedFile) -> RecognizedText {
            self.given.lock().unwrap().push(ScannedFile { data: Vec::new(), ..file });
            self.left.lock().unwrap().pop().unwrap()
        }
    }

    #[test]
    fn every_answer_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("me@example.com", "Me").unwrap();
        let inbox = rimu.core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for uid in 1..=3u32 {
            // A GIF header of 1200 by 800 pixels, then text to make the
            // files differ and large enough.
            let mut raw = format!(
                "Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: Papers\r\n\
                 Date: {uid} Jan 2026 10:00:00 +0000\r\n\
                 Content-Type: image/gif; name=a.gif\r\nContent-Disposition: attachment; filename=a.gif\r\n\
                 Content-Transfer-Encoding: 8bit\r\n\r\nGIF89a"
            )
            .into_bytes();
            raw.extend(b"\xb0\x04\x20\x03");
            raw.extend(uid.to_string().repeat(20_000).bytes());
            rimu.core.ingest(&Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None }, &raw).unwrap();
        }
        while rimu.core.index_pending(10).unwrap() > 0 {}
        assert_eq!(rimu.waiting_scans().unwrap(), 3);

        let given = Arc::new(Mutex::new(Vec::new()));
        let step = |mut answers: Vec<RecognizedText>, files| {
            answers.reverse();
            let recognizer = Answers { left: Mutex::new(answers), given: given.clone() };
            rimu.recognize_scans_step(Box::new(recognizer), files).unwrap()
        };
        let progress = |looked_at, recognized, remaining, interrupted| ScanProgress {
            looked_at,
            recognized,
            remaining,
            interrupted,
        };
        assert_eq!(step(vec![], 0), progress(0, 0, 3, false));
        assert_eq!(step(vec![RecognizedText::TryAgain], 5), progress(1, 0, 3, true));
        assert_eq!(step(vec![RecognizedText::Text { text: "a zebra".into() }], 1), progress(1, 1, 2, false));
        assert_eq!(rimu.search("zebra".into(), 0, 10).unwrap().rows.len(), 1);
        let rest = vec![RecognizedText::Failed, RecognizedText::NothingFound, RecognizedText::Failed];
        assert_eq!(step(rest, 5), progress(3, 1, 0, false));
        let given = given.lock().unwrap();
        let expected = ScannedFile {
            kind: ScannedFileKind::Picture,
            mime: "image/gif".into(),
            data: Vec::new(),
            max_pages: 30,
            max_characters: 200_000,
        };
        assert_eq!((given.len(), &given[0]), (5, &expected));
    }
}
