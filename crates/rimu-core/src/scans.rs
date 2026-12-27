//! Text in scans: pictures and PDFs made of pictures, found by the words on
//! their pages.
//!
//! Recognizing text is slow, so indexing never waits for it. While a message
//! is indexed, its attachments that may be scans only go into a queue
//! ([`scans_in`]); mail stored earlier was put there by the store's
//! migration. A background loop of the app calls [`Core::recognize_step`]
//! again and again. It takes the newest waiting attachment, reads it from
//! its message, hands it to the [`TextRecognizer`] the app implements,
//! stores the text and has the message indexed again, now with the text
//! ([`add_recognized`]).
//!
//! No lock of the store or the index is held during a recognition, and one
//! file at a time is in memory. The books are kept by the store
//! (`rimu-store/src/scans.rs`), which also says how a file that ends the app
//! is kept from ending it again and again.

use std::collections::HashSet;
use std::sync::{Mutex, PoisonError, TryLockError};

use rimu_extract::{
    extract_attachment, has_little_text, pdf_parser_busy, scan_kind, scan_size_fits, scan_type, tidy_text, Extraction,
    Limits, ScanKind,
};
use rimu_mime::{listed_attachment_data, MAX_ATTACHMENT_TEXT_CHARS};
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{ContentHash, MessageFile, QueuedScan, ScanStart, WaitingScan};

use crate::error::Result;
use crate::{AttachmentExtractor, Core};

/// The most attachments of one message that go into the queue.
const MAX_SCANS_PER_MESSAGE: usize = 20;
/// The most pages of a file the recognizer should read.
const MAX_PAGES: u32 = 30;
/// The most attachments one step looks at, most of which may turn out not
/// to be scans.
const MAX_LOOKED_AT: u64 = 32;
/// The most messages one step puts into the index again.
const INDEX_AFTER_STEP: usize = 64;
/// A picture shown inside messages of more conversations than this belongs
/// to a signature or a newsletter.
const MAX_CONVERSATIONS_WITH_PICTURE: usize = 3;

/// A file for the recognizer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScannedFile {
    /// Whether it is a picture or a PDF.
    pub kind: ScanKind,
    /// Its MIME type, told by its content: `application/pdf`, `image/jpeg`,
    /// `image/png`, `image/gif`, `image/webp`, `image/bmp`, `image/tiff` or
    /// `image/heic`.
    pub mime: &'static str,
    /// The decoded bytes, at most 30 MiB. It is what a stranger sent.
    pub data: Vec<u8>,
    /// How many pages to read, from the first on.
    pub max_pages: u32,
    /// How many characters are kept; reading can stop there.
    pub max_characters: u32,
}

/// What the recognizer says about a file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecognizedText {
    /// The text found, in reading order. Without any letter or digit it
    /// counts as [`RecognizedText::NothingFound`].
    Text(String),
    /// The file was read and has no text. Final.
    NothingFound,
    /// The file could not be read. It is tried once more after everything
    /// else that waits, then given up.
    Failed,
    /// Recognizing cannot go on now, whatever the file (the app quits, the
    /// Mac runs on battery). The step ends, and the file is the next one
    /// again. Never the answer to a problem with the file: it would come
    /// back for ever and hold up the others.
    TryAgain,
}

/// Recognizes the text in pictures. Implemented by the app.
pub trait TextRecognizer {
    /// Read the text of one file. Blocks until it is done.
    ///
    /// Input: the file. Returns what was found.
    fn recognize(&self, file: ScannedFile) -> RecognizedText;
}

/// What one step did and what is left.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RecognizeStep {
    /// Attachments looked at; zero when nothing can be done now.
    pub looked_at: u64,
    /// Files of those the recognizer read, with or without finding text.
    pub recognized: u64,
    /// Whether the recognizer asked to stop ([`RecognizedText::TryAgain`]).
    pub interrupted: bool,
    /// Attachments still waiting.
    pub remaining: u64,
}

/// Encrypted messages whose scans wait for a key.
///
/// Their attachments were listed while the message opened. It does not now
/// (the keys are not loaded yet after a start), and nothing says that it will
/// not again, so they stay in the queue and are passed over.
#[derive(Debug, Default)]
pub(crate) struct ClosedMessages {
    /// `EncryptionState::listing_changes` when they were noted: after a
    /// change of the keys or the search choice they are looked at again.
    noted_at: u64,
    /// The messages.
    ids: HashSet<DocId>,
}

/// How the text extractor answered for the PDFs of one message, in order.
///
/// The parsed message says only which attachments have text. Whether a PDF
/// without any may be a scan depends on why it has none.
#[derive(Debug, Default)]
pub(crate) struct PdfAnswers(Mutex<Vec<PdfAnswer>>);

/// The extractor's answer for one PDF.
#[derive(Debug)]
struct PdfAnswer {
    /// What the message calls it.
    filename: Option<String>,
    /// Its size in bytes.
    size: u64,
    /// Whether its pages may be pictures.
    may_be_scan: bool,
}

impl PdfAnswers {
    /// Note an answer; anything but a PDF is ignored.
    ///
    /// Inputs: what the extractor was given and what it said.
    pub(crate) fn note(&self, data: &[u8], mime: &str, filename: Option<&str>, answer: &Extraction) {
        if scan_kind(mime, filename) != Some(ScanKind::Pdf) {
            return;
        }
        let answer =
            PdfAnswer { filename: filename.map(str::to_string), size: data.len() as u64, may_be_scan: no_text(answer) };
        self.0.lock().unwrap_or_else(PoisonError::into_inner).push(answer);
    }
}

/// Whether an extractor's answer leaves open that a PDF is made of pictures.
///
/// Input: the answer. False also for a PDF that was not read to its end or
/// needs a password: nothing is known of its pages.
fn no_text(answer: &Extraction) -> bool {
    match answer {
        Extraction::Text(text) => has_little_text(text),
        Extraction::NoText => true,
        Extraction::Locked | Extraction::TimedOut | Extraction::Busy => false,
    }
}

/// The attachments of a message that may be scans.
///
/// Inputs: the message as parsed for the index, and how the extractor
/// answered for its PDFs meanwhile. A PDF the extractor was not asked about
/// (the message's allowance was used up) is to be checked for text first.
/// Returns none for a message that has no room for more attachment text.
pub(crate) fn scans_in(parsed: &ParsedMessage, answers: PdfAnswers) -> Vec<QueuedScan> {
    if room_for_text(parsed) == 0 {
        return Vec::new();
    }
    let mut answers = answers.0.into_inner().unwrap_or_else(PoisonError::into_inner);
    let mut scans = Vec::new();
    for (ord, attachment) in parsed.attachments.iter().enumerate() {
        let Some(kind) = scan_kind(&attachment.mime, attachment.filename.as_deref()) else { continue };
        let check_text = match kind {
            ScanKind::Picture => false,
            ScanKind::Pdf => {
                // The extractor is asked in this order, and of two alike the
                // later one is never asked without the earlier.
                let same = |a: &PdfAnswer| a.filename == attachment.filename && a.size == attachment.size;
                match answers.iter().position(same).map(|at| answers.remove(at)) {
                    Some(answer) if !answer.may_be_scan => continue,
                    Some(_) => false,
                    None => true,
                }
            }
        };
        if scan_size_fits(kind, attachment.size) {
            scans.push(QueuedScan { ord, check_text });
        }
    }
    scans.truncate(MAX_SCANS_PER_MESSAGE);
    scans
}

/// How many characters of attachment text a message has room for.
fn room_for_text(parsed: &ParsedMessage) -> usize {
    let used: usize = parsed.attachments.iter().filter_map(|a| a.text.as_ref()).map(|text| text.chars().count()).sum();
    MAX_ATTACHMENT_TEXT_CHARS.saturating_sub(used)
}

/// Give a message's attachments the text recognized in them.
///
/// Inputs: the message as parsed for the index, and the texts by the
/// attachment's position. The text goes after what the file has of its own,
/// as far as the message has room for attachment text.
pub(crate) fn add_recognized(parsed: &mut ParsedMessage, texts: Vec<(usize, String)>) {
    let mut room = room_for_text(parsed);
    for (ord, recognized) in texts {
        let Some(attachment) = parsed.attachments.get_mut(ord) else { continue };
        let text = attachment.text.get_or_insert_default();
        if !text.is_empty() && room > 0 {
            text.push('\n');
            room -= 1;
        }
        text.extend(recognized.chars().take(room));
        room = room.saturating_sub(recognized.chars().count());
    }
}

/// What reading a waiting attachment came to.
enum Opened {
    /// A file for the recognizer, with its hash.
    File(ScannedFile, ContentHash),
    /// Not a scan: it leaves the queue.
    NotAScan,
    /// It cannot be told now; it stays in the queue.
    Later,
}

impl Core {
    /// Recognize the text in a few of the attachments that wait for it.
    ///
    /// Inputs: the recognizer and the most files to work on in this call;
    /// with zero, what waits is only counted. Made to be called again and
    /// again from a low-priority background loop: every file is settled in
    /// the store before the next one is taken, so the work goes on where it
    /// stopped after a restart. Messages that gained text are put into the
    /// keyword index before it returns, as far as the queue of
    /// [`Core::index_pending`] is short. A file whose recognition ended the app is
    /// tried once more after all others, then given up. While another call
    /// is running nothing is done. Returns what was done and what is left,
    /// or the first error of the store or the index.
    pub fn recognize_step(&self, recognizer: &dyn TextRecognizer, max_files: usize) -> Result<RecognizeStep> {
        let limits = Limits::default();
        let extract = |data: &[u8], mime: &str, name: Option<&str>| extract_attachment(data, mime, name, &limits);
        self.recognize_step_with(recognizer, max_files, &extract, &pdf_parser_busy)
    }

    /// How many attachments wait for [`Core::recognize_step`]. Mail that is
    /// only in Trash or Spam is not counted.
    pub fn waiting_scans(&self) -> Result<u64> {
        Ok(self.store.waiting_scan_count()?)
    }

    /// The body of [`Core::recognize_step`], with the text extractor and the
    /// PDF parser's busy check passed in so tests can stand in for them.
    fn recognize_step_with(
        &self,
        recognizer: &dyn TextRecognizer,
        max_files: usize,
        extract: AttachmentExtractor<'_>,
        parser_busy: &dyn Fn() -> bool,
    ) -> Result<RecognizeStep> {
        let _running = match self.recognizing.try_lock() {
            Ok(guard) => guard,
            Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
            Err(TryLockError::WouldBlock) => {
                return Ok(RecognizeStep { remaining: self.waiting_scans()?, ..RecognizeStep::default() });
            }
        };
        let mut step = RecognizeStep::default();
        // Files that took time: parsed as a PDF or handed to the recognizer.
        let mut worked = 0;
        let mut gained_text = false;
        while worked < max_files && step.looked_at < MAX_LOOKED_AT && !step.interrupted {
            let Some(waiting) = self.store.waiting_scan(&self.closed_messages(), !parser_busy())? else { break };
            step.looked_at += 1;
            let (file, hash) = match self.open_scan(&waiting, extract)? {
                Opened::File(file, hash) => (file, hash),
                Opened::NotAScan => {
                    worked += usize::from(waiting.check_text);
                    self.store.dismiss_scan(waiting.doc_id, waiting.ord)?;
                    continue;
                }
                Opened::Later => {
                    worked += usize::from(waiting.check_text);
                    continue;
                }
            };
            match self.while_not_indexing(|| self.store.start_scan(waiting.doc_id, waiting.ord, &hash))? {
                ScanStart::Started => {}
                ScanStart::Known => {
                    // Perhaps: the store queued the message if there is one.
                    gained_text = true;
                    continue;
                }
                ScanStart::GivenUp => {
                    tracing::warn!(id = waiting.doc_id, ord = waiting.ord, "gave up recognizing the text of a file");
                    continue;
                }
                ScanStart::Gone => continue,
            }
            worked += 1;
            // Nothing is locked here, however long it takes.
            let text = match recognizer.recognize(file) {
                RecognizedText::Text(text) if text.chars().any(char::is_alphanumeric) => {
                    tidy_text(&text, MAX_ATTACHMENT_TEXT_CHARS).unwrap_or_default()
                }
                RecognizedText::Text(_) | RecognizedText::NothingFound => String::new(),
                RecognizedText::Failed => {
                    let given_up = self.store.fail_scan(&hash)?;
                    tracing::warn!(id = waiting.doc_id, ord = waiting.ord, given_up, "recognizing text failed");
                    continue;
                }
                RecognizedText::TryAgain => {
                    self.store.postpone_scan(&hash)?;
                    step.interrupted = true;
                    continue;
                }
            };
            step.recognized += 1;
            // Deleted meanwhile, or no longer to be kept: then it is dropped.
            let kept = self.while_not_indexing(|| self.store.finish_scan(&hash, &text))?;
            gained_text |= kept && !text.is_empty();
        }
        if gained_text {
            self.index_pending_with(INDEX_AFTER_STEP, extract, parser_busy)?;
        }
        step.remaining = self.waiting_scans()?;
        Ok(step)
    }

    /// Run a short write that queues messages for the index, while no batch
    /// is being indexed: a message of that batch, read without the new text,
    /// would be marked as indexed after it was queued.
    ///
    /// Input: the write. Returns its result.
    fn while_not_indexing<T>(&self, write: impl FnOnce() -> rimu_store::Result<T>) -> Result<T> {
        let _gate = self.index_gate.lock().unwrap_or_else(PoisonError::into_inner);
        Ok(write()?)
    }

    /// The encrypted messages to pass over now.
    ///
    /// Returns none once the keys or the search choice changed since they
    /// were noted.
    fn closed_messages(&self) -> HashSet<DocId> {
        let mut closed = self.closed_scans.lock().unwrap_or_else(PoisonError::into_inner);
        let now = self.encryption.listing_changes();
        if closed.noted_at != now {
            *closed = ClosedMessages { noted_at: now, ids: HashSet::new() };
        }
        closed.ids.clone()
    }

    /// Read a waiting attachment and decide whether it is a scan.
    ///
    /// Inputs: the attachment and the text extractor, which is asked only
    /// about a PDF nobody looked at yet. The cheap questions come first:
    /// the message is read from disk only for a file that may be one by its
    /// type, and nothing of it but the file is kept. Returns the file, or
    /// what to do with the attachment; an error only for trouble with the
    /// store itself.
    fn open_scan(&self, waiting: &WaitingScan, extract: AttachmentExtractor<'_>) -> Result<Opened> {
        let Some(kind) = scan_kind(&waiting.mime, waiting.filename.as_deref()) else { return Ok(Opened::NotAScan) };
        if !scan_size_fits(kind, waiting.size) || (kind == ScanKind::Picture && self.is_repeated_picture(waiting)?) {
            return Ok(Opened::NotAScan);
        }
        let raw = match self.store.message_file(waiting.doc_id)? {
            MessageFile::Read(raw) => raw,
            // Its row is gone, or it is passed over until it can be read.
            MessageFile::Purged | MessageFile::Unreadable => return Ok(Opened::Later),
        };
        // An encrypted message only as far as the store may keep it.
        let changes = self.encryption.listing_changes();
        let Some(readable) = self.keepable(raw) else {
            let mut closed = self.closed_scans.lock().unwrap_or_else(PoisonError::into_inner);
            if closed.noted_at == changes {
                closed.ids.insert(waiting.doc_id);
            }
            return Ok(Opened::Later);
        };
        let Some(attachment) = listed_attachment_data(&readable, waiting.ord) else { return Ok(Opened::NotAScan) };
        drop(readable);
        if attachment.mime != waiting.mime || attachment.data.len() as u64 != waiting.size {
            // Not the attachment the row describes.
            return Ok(Opened::NotAScan);
        }
        let data = attachment.data;
        let Some(mime) = scan_type(kind, &data) else { return Ok(Opened::NotAScan) };
        if waiting.check_text && kind == ScanKind::Pdf {
            let answer = extract(&data, &waiting.mime, waiting.filename.as_deref());
            if answer == Extraction::Busy {
                return Ok(Opened::Later);
            }
            if !no_text(&answer) {
                return Ok(Opened::NotAScan);
            }
        }
        let hash = ContentHash::of(&data);
        let max_characters = MAX_ATTACHMENT_TEXT_CHARS as u32;
        Ok(Opened::File(ScannedFile { kind, mime, data, max_pages: MAX_PAGES, max_characters }, hash))
    }

    /// Whether a picture is part of a signature or a template.
    ///
    /// Input: the attachment. Such a picture is shown inside the text of
    /// many messages; one in the answers of a single conversation is the
    /// same picture quoted. Returns false for a picture that is only
    /// attached, however often it was sent.
    fn is_repeated_picture(&self, waiting: &WaitingScan) -> Result<bool> {
        if !waiting.inline {
            return Ok(false);
        }
        let limit = MAX_CONVERSATIONS_WITH_PICTURE + 1;
        Ok(self.store.conversations_with_picture(&waiting.mime, waiting.size, limit)? == limit)
    }
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::sync::atomic::{AtomicBool, Ordering};

    use rimu_model::ParsedAttachment;
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// A recognizer that finds the same text in everything.
    struct Finds {
        /// The text.
        text: &'static str,
        /// The files it was given.
        files: RefCell<Vec<ScannedFile>>,
    }

    impl Finds {
        /// A recognizer that has seen nothing yet. Input: its text.
        fn new(text: &'static str) -> Self {
            Self { text, files: RefCell::default() }
        }
    }

    impl TextRecognizer for Finds {
        fn recognize(&self, file: ScannedFile) -> RecognizedText {
            self.files.borrow_mut().push(file);
            RecognizedText::Text(self.text.to_string())
        }
    }

    /// A core with an Inbox that holds one message with PDFs named `0.pdf`,
    /// `1.pdf` and so on. Input: how many. Returns the message too.
    fn core_with_pdfs(pdfs: usize) -> (tempfile::TempDir, Core, DocId) {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let mut raw = "Message-ID: <1@x>\r\nFrom: a@example.com\r\nSubject: Papers\r\n\
             Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\n\r\nsee attached\r\n"
            .to_string();
        for n in 0..pdfs {
            raw.push_str(&format!(
                "--b\r\nContent-Type: application/pdf\r\n\
                 Content-Disposition: attachment; filename=\"{n}.pdf\"\r\n\r\n%PDF-1.4 number {n}\r\n"
            ));
        }
        raw.push_str("--b--\r\n");
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let id = core.ingest(&location, raw.as_bytes()).unwrap().doc_id;
        (dir, core, id)
    }

    /// Whether the message is found.
    fn found(core: &Core, query: &str) -> bool {
        !core.search(query, 10, 0).unwrap().rows.is_empty()
    }

    /// More than a page of text needs to count as one.
    const REAL_TEXT: &str = "This agreement between landlord and tenant covers the apartment described below, \
        including furniture, heating, parking and the garden behind the house.";

    #[test]
    fn only_a_pdf_without_text_waits_after_indexing() {
        let (_dir, core, _) = core_with_pdfs(5);
        let extract = |_: &[u8], _: &str, name: Option<&str>| match name {
            Some("0.pdf") => Extraction::Text(REAL_TEXT.to_string()),
            Some("1.pdf") => Extraction::Text("Scanned with Acme, page 1".to_string()),
            Some("2.pdf") => Extraction::NoText,
            Some("3.pdf") => Extraction::Locked,
            Some("4.pdf") => Extraction::TimedOut,
            other => panic!("{other:?}"),
        };
        core.index_pending_with(10, &extract, &|| false).unwrap();
        assert_eq!(core.waiting_scans().unwrap(), 2);
        let recognizer = Finds::new("zebra crossing");
        let step = core.recognize_step_with(&recognizer, 10, &extract, &|| false).unwrap();
        assert_eq!(step, RecognizeStep { looked_at: 2, recognized: 2, interrupted: false, remaining: 0 });
        let files = recognizer.files.into_inner();
        let numbers: Vec<_> = files.iter().map(|file| String::from_utf8_lossy(&file.data).into_owned()).collect();
        assert_eq!(numbers, ["%PDF-1.4 number 1", "%PDF-1.4 number 2"]);
        assert_eq!((files[0].kind, files[0].mime), (ScanKind::Pdf, "application/pdf"));
        // The text the PDF had stays beside the recognized one.
        core.store().reset_indexed().unwrap();
        core.index_pending_with(10, &extract, &|| false).unwrap();
        assert!(found(&core, "zebra") && found(&core, "acme") && found(&core, "landlord"));
        assert_eq!(core.waiting_scans().unwrap(), 0);
    }

    /// PDFs of mail stored before the queue existed are looked at when their
    /// turn comes, one parse at a time and not while the parser is stuck.
    #[test]
    fn older_pdfs_are_checked_for_text_first() {
        let (_dir, core, id) = core_with_pdfs(4);
        core.store().mark_indexed(&[id]).unwrap();
        let scans = (0..4).map(|ord| QueuedScan { ord, check_text: true }).collect();
        core.store().queue_scans(&[(id, scans)]).unwrap();
        let busy = AtomicBool::new(true);
        let extract = |_: &[u8], _: &str, name: Option<&str>| match name {
            _ if busy.load(Ordering::SeqCst) => Extraction::Busy,
            Some("0.pdf") => Extraction::Text(REAL_TEXT.to_string()),
            Some("1.pdf") => Extraction::TimedOut,
            Some("2.pdf") => Extraction::Locked,
            Some("3.pdf") => Extraction::NoText,
            other => panic!("{other:?}"),
        };
        let recognizer = Finds::new("zebra");
        let is_busy = || busy.load(Ordering::SeqCst);
        let step = |files| core.recognize_step_with(&recognizer, files, &extract, &is_busy).unwrap();
        assert_eq!(step(10), RecognizeStep { remaining: 4, ..Default::default() }, "nothing while it is busy");
        busy.store(false, Ordering::SeqCst);
        assert_eq!(step(0), RecognizeStep { remaining: 4, ..Default::default() }, "only counted");
        assert_eq!(step(1), RecognizeStep { looked_at: 1, remaining: 3, ..Default::default() }, "a parse is work");
        assert_eq!(step(10), RecognizeStep { looked_at: 3, recognized: 1, interrupted: false, remaining: 0 });
        assert_eq!(recognizer.files.borrow().len(), 1);
    }

    /// A parser that got stuck between the check and the parse leaves the
    /// PDF in the queue, and the step ends.
    #[test]
    fn a_pdf_the_busy_parser_refused_stays() {
        let (_dir, core, id) = core_with_pdfs(1);
        core.store().queue_scans(&[(id, vec![QueuedScan { ord: 0, check_text: true }])]).unwrap();
        let extract = |_: &[u8], _: &str, _: Option<&str>| Extraction::Busy;
        let step = core.recognize_step_with(&Finds::new("zebra"), 2, &extract, &|| false).unwrap();
        assert_eq!(step, RecognizeStep { looked_at: 2, recognized: 0, interrupted: false, remaining: 1 });
    }

    /// A message of a text and attachments. Input: per attachment its type,
    /// size and text.
    fn parsed(attachments: &[(&str, u64, Option<String>)]) -> ParsedMessage {
        let attachments = attachments
            .iter()
            .map(|(mime, size, text)| ParsedAttachment {
                mime: mime.to_string(),
                size: *size,
                text: text.clone(),
                ..Default::default()
            })
            .collect();
        ParsedMessage { attachments, ..Default::default() }
    }

    #[test]
    fn a_message_queues_a_limited_number_of_likely_scans() {
        let kinds = [
            ("image/png", 50_000, None),
            ("image/png", 2_000, None),
            ("text/plain", 50_000, None),
            ("application/pdf", 900, None),
        ];
        let expected = [QueuedScan { ord: 0, check_text: false }, QueuedScan { ord: 3, check_text: true }];
        assert_eq!(scans_in(&parsed(&kinds), PdfAnswers::default()), expected);
        let many = vec![("image/png", 50_000, None); 50];
        assert_eq!(scans_in(&parsed(&many), PdfAnswers::default()).len(), MAX_SCANS_PER_MESSAGE);
        let full = [("text/plain", 9, Some("x".repeat(MAX_ATTACHMENT_TEXT_CHARS))), ("image/png", 50_000, None)];
        assert!(scans_in(&parsed(&full), PdfAnswers::default()).is_empty(), "no room for more text");
    }

    #[test]
    fn recognized_text_shares_the_messages_limit() {
        let long = "ж".repeat(MAX_ATTACHMENT_TEXT_CHARS - 10);
        let mut message =
            parsed(&[("text/plain", 9, Some(long)), ("application/pdf", 9, Some("ab".into())), ("image/png", 9, None)]);
        let texts = vec![(1, "щуки".to_string()), (2, "zebra".to_string()), (7, "nowhere".to_string())];
        add_recognized(&mut message, texts);
        assert_eq!(message.attachments[1].text.as_deref(), Some("ab\nщуки"));
        assert_eq!(message.attachments[2].text.as_deref(), Some("zeb"));
        assert_eq!(room_for_text(&message), 0);
        add_recognized(&mut message, vec![(1, "more".to_string())]);
        assert_eq!(message.attachments[1].text.as_deref(), Some("ab\nщуки"));
    }
}
