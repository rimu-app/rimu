//! PDF text extraction using `pdf-extract`, isolated against panics and hangs.

use std::sync::mpsc;
use std::time::Duration;

/// Maximum wall-clock time granted to the PDF parser.
const TIMEOUT: Duration = Duration::from_secs(30);
/// Stack size for the parser thread; PDFs can nest deeply.
const STACK_BYTES: usize = 64 * 1024 * 1024;

/// Extract text from a PDF.
///
/// Behavior: runs `pdf-extract` on a dedicated thread with a large stack,
/// catches panics, and gives up after a timeout (the stuck thread is
/// abandoned). Encrypted, corrupt, or unparseable files yield `None`.
/// Inputs: the PDF bytes. Returns the raw text or `None` on any failure.
pub fn extract_pdf(data: &[u8]) -> Option<String> {
    let owned = data.to_vec();
    let (tx, rx) = mpsc::channel::<Option<String>>();
    let spawned =
        std::thread::Builder::new().name("rimu-extract-pdf".into()).stack_size(STACK_BYTES).spawn(move || {
            let result = std::panic::catch_unwind(|| pdf_extract::extract_text_from_mem(&owned));
            let text = match result {
                Ok(Ok(text)) => Some(text),
                Ok(Err(_)) | Err(_) => None,
            };
            // The receiver may have timed out already; ignoring that is fine.
            let _ = tx.send(text);
        });
    spawned.ok()?;
    rx.recv_timeout(TIMEOUT).ok().flatten()
}
