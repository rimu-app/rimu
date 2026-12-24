//! PDF text extraction using `pdf-extract`, isolated against panics and hangs.
//!
//! The parser runs on its own thread with a large stack and is given
//! [`TIMEOUT`]. Rust cannot stop a thread, so a parse that overruns keeps
//! running after the caller has given up. To keep that from piling up, at
//! most one parser thread exists at a time ([`ParserSlot`]): while a parse
//! that overran is still running, further PDFs are refused at once
//! ([`Extraction::Busy`], "try later") instead of starting another thread.
//! The worst case is one busy core until that parse ends or the process
//! quits.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Mutex};
use std::time::Duration;

use crate::Extraction;

/// Maximum wall-clock time granted to the PDF parser.
const TIMEOUT: Duration = Duration::from_secs(30);
/// Stack size for the parser thread; PDFs can nest deeply.
const STACK_BYTES: usize = 64 * 1024 * 1024;

/// The one parser thread allowed at a time.
struct ParserSlot {
    /// Held by the caller for the whole of its parse, so callers take turns.
    turn: Mutex<()>,
    /// True from the moment a parser thread is started until its parse has
    /// ended, also after its caller gave up waiting.
    running: AtomicBool,
}

impl ParserSlot {
    /// A free slot.
    ///
    /// Returns a slot with no parser running.
    const fn new() -> Self {
        Self { turn: Mutex::new(()), running: AtomicBool::new(false) }
    }

    /// Whether a parser thread is running in this slot.
    ///
    /// Returns true while a parse runs, also one whose caller gave up
    /// waiting for it; false when the next PDF would get a parser at once
    /// (or after the parse in progress, which ends in time).
    fn is_busy(&self) -> bool {
        self.running.load(Ordering::SeqCst)
    }
}

/// Whether the PDF parser is busy.
///
/// Returns true while a parse is running, in particular one that overran
/// its time and was abandoned, during which every PDF is answered with
/// [`Extraction::Busy`]. Callers that put such PDFs aside use it to see
/// when trying them again can succeed.
pub fn parser_busy() -> bool {
    SLOT.is_busy()
}

/// The slot every real PDF parse goes through.
static SLOT: ParserSlot = ParserSlot::new();

/// Extract text from a PDF.
///
/// Behavior: runs `pdf-extract` on a thread with a large stack, catches
/// panics, and gives up after [`TIMEOUT`]. Only one parser thread exists at
/// a time: a call waits while another call's parse runs, and answers
/// [`Extraction::Busy`] at once while a parse whose caller already gave up
/// is still running. The input size is capped by the caller
/// (`Limits::max_input_bytes`).
/// Inputs: the PDF bytes. Returns the raw text (empty for a file made of
/// pictures), [`Extraction::Locked`] when the file needs a password,
/// [`Extraction::NoText`] when it is corrupt or unparseable,
/// [`Extraction::TimedOut`] when this parse overran, or [`Extraction::Busy`]
/// when the parser was still busy with an earlier file that overran.
pub fn extract_pdf(data: &[u8]) -> Extraction {
    let found = extract_with(data, &SLOT, TIMEOUT, |bytes: &[u8]| pdf_extract::extract_text_from_mem(bytes).ok());
    // The parser opens an encrypted file that has an empty password.
    if found == Extraction::NoText && is_encrypted(data) {
        return Extraction::Locked;
    }
    found
}

/// Whether a PDF is encrypted.
///
/// Input: the PDF bytes. The trailer that names the encryption is never
/// compressed or encrypted itself, so its key is looked for in the bytes.
fn is_encrypted(data: &[u8]) -> bool {
    data.windows(8).any(|bytes| bytes == b"/Encrypt")
}

/// Run one parse through a slot; the body of [`extract_pdf`], with the
/// slot, the time limit and the parser passed in so tests can use a fake.
///
/// Inputs: the PDF bytes, the slot, how long to wait for the parse, and the
/// parser (`None` for a file it cannot read). Returns the parser's text;
/// `NoText` when it found none, failed or panicked, or the thread could not
/// be started; `TimedOut` when it overran `timeout`; `Busy` when the slot's
/// previous parse is still running.
fn extract_with<F>(data: &[u8], slot: &'static ParserSlot, timeout: Duration, parse: F) -> Extraction
where
    F: FnOnce(&[u8]) -> Option<String> + Send + 'static,
{
    // Nothing panics while the lock is held, but a poisoned lock is still usable.
    let _turn = slot.turn.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    if slot.running.swap(true, Ordering::SeqCst) {
        // An earlier parse overran and is still running: do not start a second one.
        return Extraction::Busy;
    }
    let owned = data.to_vec();
    let (tx, rx) = mpsc::channel::<Option<String>>();
    let spawned =
        std::thread::Builder::new().name("rimu-extract-pdf".into()).stack_size(STACK_BYTES).spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| parse(&owned)));
            let text = result.ok().flatten();
            // Free the slot before answering, so a caller that got the
            // answer never finds the slot still taken by this parse.
            slot.running.store(false, Ordering::SeqCst);
            // The receiver may have timed out already; ignoring that is fine.
            let _ = tx.send(text);
        });
    if spawned.is_err() {
        slot.running.store(false, Ordering::SeqCst);
        return Extraction::NoText;
    }
    match rx.recv_timeout(timeout) {
        Ok(Some(text)) => Extraction::Text(text),
        Ok(None) | Err(mpsc::RecvTimeoutError::Disconnected) => Extraction::NoText,
        Err(mpsc::RecvTimeoutError::Timeout) => Extraction::TimedOut,
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicUsize;
    use std::sync::Arc;
    use std::time::Instant;

    use super::*;

    /// A slot of its own for one test, so tests do not share the real one.
    fn fresh_slot() -> &'static ParserSlot {
        Box::leak(Box::new(ParserSlot::new()))
    }

    /// A parser that answers with the text it was given and counts its calls.
    fn quick(calls: &Arc<AtomicUsize>) -> impl FnOnce(&[u8]) -> Option<String> + Send + 'static {
        let calls = Arc::clone(calls);
        move |bytes: &[u8]| {
            calls.fetch_add(1, Ordering::SeqCst);
            Some(String::from_utf8_lossy(bytes).into_owned())
        }
    }

    /// After a parse overruns, the next PDF is refused at once without
    /// starting a parser; once the stuck parse ends, parsing works again.
    #[test]
    fn a_stuck_parse_blocks_further_parsers_until_it_ends() {
        let slot = fresh_slot();
        let calls = Arc::new(AtomicUsize::new(0));
        let (release, released) = mpsc::channel::<()>();
        let stuck_calls = Arc::clone(&calls);
        let stuck = move |_: &[u8]| {
            stuck_calls.fetch_add(1, Ordering::SeqCst);
            let _ = released.recv();
            Some("late".to_string())
        };
        assert_eq!(extract_with(b"a", slot, Duration::from_millis(50), stuck), Extraction::TimedOut);
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert!(slot.is_busy(), "the abandoned parse still holds the slot");

        let started = Instant::now();
        assert_eq!(
            extract_with(b"b", slot, Duration::from_secs(5), quick(&calls)),
            Extraction::Busy,
            "refused while stuck"
        );
        assert!(started.elapsed() < Duration::from_secs(1), "refused at once: {:?}", started.elapsed());
        assert_eq!(calls.load(Ordering::SeqCst), 1, "no second parser was started");

        release.send(()).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        while slot.running.load(Ordering::SeqCst) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(!slot.is_busy());
        assert_eq!(extract_with(b"c", slot, Duration::from_secs(5), quick(&calls)), Extraction::Text("c".to_string()));
        assert_eq!(calls.load(Ordering::SeqCst), 2);
    }

    /// A parse that ends in time leaves the slot free for the next one.
    #[test]
    fn parses_in_time_follow_each_other() {
        let slot = fresh_slot();
        let calls = Arc::new(AtomicUsize::new(0));
        for text in ["one", "two", "three"] {
            assert_eq!(
                extract_with(text.as_bytes(), slot, Duration::from_secs(5), quick(&calls)),
                Extraction::Text(text.to_string())
            );
        }
        assert_eq!(calls.load(Ordering::SeqCst), 3);
        assert!(!slot.running.load(Ordering::SeqCst));
    }

    /// A file the parser cannot read is locked when it is encrypted.
    #[test]
    fn an_unreadable_file_is_locked_only_when_encrypted() {
        assert_eq!(extract_pdf(b"%PDF-1.4 broken"), Extraction::NoText);
        assert_eq!(extract_pdf(b"%PDF-1.4 broken trailer <</Encrypt 5 0 R>>"), Extraction::Locked);
    }

    /// A panicking parser yields `None` and frees the slot.
    #[test]
    fn a_panic_is_contained_and_frees_the_slot() {
        let slot = fresh_slot();
        let panicking = |_: &[u8]| -> Option<String> { panic!("parser bug") };
        assert_eq!(extract_with(b"x", slot, Duration::from_secs(5), panicking), Extraction::NoText);
        let calls = Arc::new(AtomicUsize::new(0));
        assert_eq!(
            extract_with(b"ok", slot, Duration::from_secs(5), quick(&calls)),
            Extraction::Text("ok".to_string())
        );
    }

    /// Callers that arrive together take turns; none is refused.
    #[test]
    fn concurrent_callers_take_turns() {
        let slot = fresh_slot();
        let calls = Arc::new(AtomicUsize::new(0));
        let handles: Vec<_> = (0..4)
            .map(|index| {
                let calls = Arc::clone(&calls);
                std::thread::spawn(move || {
                    let text = format!("t{index}");
                    let slow = move |bytes: &[u8]| {
                        calls.fetch_add(1, Ordering::SeqCst);
                        std::thread::sleep(Duration::from_millis(20));
                        Some(String::from_utf8_lossy(bytes).into_owned())
                    };
                    (extract_with(text.as_bytes(), slot, Duration::from_secs(5), slow), text)
                })
            })
            .collect();
        for handle in handles {
            let (got, text) = handle.join().unwrap();
            assert_eq!(got, Extraction::Text(text));
        }
        assert_eq!(calls.load(Ordering::SeqCst), 4);
    }
}
