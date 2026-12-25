//! Download a pinned model into the cache, resumably and verified.
//!
//! [`download_model`] fetches every file of a [`ModelSpec`] that is not in
//! the cache yet. A file is written to `downloads/<name>.part`, continued
//! from where an earlier attempt stopped (HTTP `Range`), checked against its
//! size and BLAKE3 hash, and only then moved into the snapshot. A file
//! already in the snapshot is hashed too, unless the record of checked files
//! vouches for it. `refs/main` and then that record are written last, so
//! [`ModelSpec::is_ready`] is true only for a complete model and
//! [`ModelSpec::is_verified`] only for one whose every file matched its hash.
//!
//! [`verify_or_download_model`], which both the app and the CLI call, insists
//! on the pinned commit with every file verified, hashing or fetching whatever
//! is not. [`download_model`] takes a ready cache as it is; neither calls it.
//!
//! The network sits behind [`ModelFetch`], one GET per call without
//! following redirects; this module follows them itself (HTTPS only, a few
//! hops) so the rules are tested here.

use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::model_files::{ModelFile, ModelSpec};

/// Redirects followed for one file before giving up.
const MAX_REDIRECTS: usize = 4;
/// Tries per file; each continues from the bytes already on disk.
const ATTEMPTS: usize = 3;
/// Progress is reported after at least this many new bytes.
const PROGRESS_STEP: u64 = 256 * 1024;

/// What one GET answered.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FetchReply {
    /// The status code.
    pub status: u16,
    /// The `Location` header as an absolute URL, if any.
    pub location: Option<String>,
}

/// Receives the body of a successful GET.
pub trait FetchSink {
    /// Called once before the first chunk of a 200 or 206 reply.
    ///
    /// Input: whether the reply continues from the requested offset (206)
    /// or starts at the first byte (200). Returns an error to stop.
    fn begin(&mut self, resumed: bool) -> std::io::Result<()>;

    /// Called for each chunk of the body, in order.
    ///
    /// Input: the bytes. Returns an error to stop the transfer.
    fn write(&mut self, chunk: &[u8]) -> std::io::Result<()>;
}

/// Fetches one URL, one hop.
pub trait ModelFetch: Send + Sync {
    /// GET a URL without following redirects.
    ///
    /// Inputs: the absolute URL, the byte to start from (sent as `Range`
    /// when above zero) and the sink for a 200 or 206 body. Returns the
    /// status and redirect target, or a description of what failed
    /// (including an error the sink returned).
    fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<FetchReply, String>;
}

/// Why a model download stopped.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ModelDownloadError {
    /// The caller asked to stop; what was downloaded is kept.
    #[error("the download was stopped")]
    Cancelled,
    /// The request failed or ended early, after every retry.
    #[error("{0}")]
    Network(String),
    /// The server answered a file with a status that is not a success.
    #[error("the server answered {status} for {file}")]
    Status {
        /// Path of the file inside the repository.
        file: String,
        /// The status code.
        status: u16,
    },
    /// A redirect led somewhere not allowed, or there were too many.
    #[error("redirect refused for {file}: {reason}")]
    Redirect {
        /// Path of the file inside the repository.
        file: String,
        /// What was wrong with it.
        reason: String,
    },
    /// A complete file did not have the expected content; it was removed.
    #[error("{file} arrived damaged")]
    Corrupt {
        /// Path of the file inside the repository.
        file: String,
    },
    /// A file could not be written, read or moved.
    #[error("could not store the model: {0}")]
    Storage(String),
}

/// Bytes downloaded so far, out of the whole model.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ModelDownloadProgress {
    /// Bytes on disk, complete files and the part in progress.
    pub done: u64,
    /// Size of the whole model.
    pub total: u64,
}

/// Download every missing file of a model into the cache.
///
/// Inputs: the model, the cache directory, the fetcher, a flag that stops
/// the download when set, and a callback given the progress (first with what
/// is already on disk, then about every 256 KB, last with `done == total`).
/// Returns `Ok(())` once the model [is ready](ModelSpec::is_ready), also
/// when it already was (nothing is fetched then); otherwise why it stopped.
/// Stopping keeps partial files, so the next call continues.
pub fn download_model(
    spec: &ModelSpec,
    cache_dir: &Path,
    fetch: &dyn ModelFetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(ModelDownloadProgress),
) -> Result<(), ModelDownloadError> {
    if spec.is_ready(cache_dir) {
        let total = spec.total_size();
        progress(ModelDownloadProgress { done: total, total });
        return Ok(());
    }
    download_pinned(spec, cache_dir, fetch, cancel, progress)
}

/// Make sure the pinned commit of a model is in the cache with every file
/// verified, downloading what is missing or damaged.
///
/// Inputs: as [`download_model`]. Unlike it, a cache that is only
/// [ready](ModelSpec::is_ready) is not enough: when the model is not
/// [verified](ModelSpec::is_verified) (another commit, or files never
/// checked), each file of the pinned commit already on disk is hashed and
/// kept when it matches, and the rest are fetched. A complete, matching cache
/// is therefore verified without any request. Returns `Ok(())` once the model
/// is verified; otherwise why it stopped.
pub fn verify_or_download_model(
    spec: &ModelSpec,
    cache_dir: &Path,
    fetch: &dyn ModelFetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(ModelDownloadProgress),
) -> Result<(), ModelDownloadError> {
    if spec.is_verified(cache_dir) {
        let total = spec.total_size();
        progress(ModelDownloadProgress { done: total, total });
        return Ok(());
    }
    download_pinned(spec, cache_dir, fetch, cancel, progress)
}

/// Verify the pinned commit of a model from the files on disk, without
/// any network.
///
/// Behavior: a model already [verified](ModelSpec::is_verified) is taken
/// as it is (only metadata is read). Otherwise, when every file of the
/// pinned commit is in the snapshot with its pinned size, each file the
/// record of checked files does not vouch for is hashed; if all match,
/// `refs/main` and the record are written, so the hashing happens once. A
/// file with the pinned size and other content is removed, so it is not
/// hashed again and a download fetches it. A cache of another commit or
/// with files missing is left as it is. Hashing the real model (487 MB)
/// takes a second or two: call it off the main thread.
/// Inputs: the model and the cache directory. Returns whether the model is
/// verified now, or a storage error when a file cannot be read, removed
/// or recorded.
pub fn verify_model_on_disk(spec: &ModelSpec, cache_dir: &Path) -> Result<bool, ModelDownloadError> {
    if spec.is_verified(cache_dir) {
        return Ok(true);
    }
    let complete = spec.files.iter().all(|file| {
        std::fs::metadata(spec.file_path(cache_dir, file)).is_ok_and(|meta| meta.is_file() && meta.len() == file.size)
    });
    if !complete {
        return Ok(false);
    }
    for file in spec.files {
        let path = spec.file_path(cache_dir, file);
        if !spec.marker_vouches(cache_dir, file) && hash_file(&path).map_err(storage)? != file.blake3 {
            std::fs::remove_file(&path).map_err(storage)?;
            return Ok(false);
        }
    }
    write_ref(&spec.ref_path(cache_dir), spec.revision)?;
    spec.write_marker(cache_dir).map_err(storage)?;
    Ok(true)
}

/// Bring every file of the pinned commit into the snapshot, then write
/// `refs/main` and the record of checked files.
///
/// Inputs: as [`download_model`]. Files already in place are kept when the
/// record vouches for them or their hash matches. Returns `Ok(())` once all
/// files are in place and recorded; otherwise why it stopped.
fn download_pinned(
    spec: &ModelSpec,
    cache_dir: &Path,
    fetch: &dyn ModelFetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(ModelDownloadProgress),
) -> Result<(), ModelDownloadError> {
    let total = spec.total_size();
    let mut done_before: u64 = 0;
    for file in spec.files {
        download_file(spec, cache_dir, file, fetch, cancel, &mut |in_file| {
            progress(ModelDownloadProgress { done: done_before + in_file, total });
        })?;
        done_before += file.size;
    }
    let ref_path = spec.ref_path(cache_dir);
    write_ref(&ref_path, spec.revision)?;
    spec.write_marker(cache_dir).map_err(storage)?;
    progress(ModelDownloadProgress { done: total, total });
    Ok(())
}

/// Write the commit name the cache now holds.
///
/// Inputs: the `refs/main` path and the commit. Returns a storage error if
/// the folder or file cannot be written.
fn write_ref(ref_path: &Path, revision: &str) -> Result<(), ModelDownloadError> {
    if let Some(parent) = ref_path.parent() {
        std::fs::create_dir_all(parent).map_err(storage)?;
    }
    std::fs::write(ref_path, revision).map_err(storage)
}

/// Turn an I/O error into [`ModelDownloadError::Storage`].
///
/// Input: the error. Returns the storage error with its text.
fn storage(error: std::io::Error) -> ModelDownloadError {
    ModelDownloadError::Storage(error.to_string())
}

/// Size of a file, zero when it does not exist.
///
/// Input: the path. Returns its length in bytes.
fn file_len(path: &Path) -> u64 {
    std::fs::metadata(path).map(|meta| meta.len()).unwrap_or(0)
}

/// Make sure one file of the model is in the snapshot.
///
/// Inputs: the model, the cache directory, the file, the fetcher, the stop
/// flag and a callback given the bytes of this file on disk. A file already
/// in the snapshot with the pinned size is kept when the record of checked
/// files vouches for it or its hash matches, and removed and fetched again
/// otherwise. Returns `Ok(())` when the verified file is in place.
fn download_file(
    spec: &ModelSpec,
    cache_dir: &Path,
    file: &ModelFile,
    fetch: &dyn ModelFetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(u64),
) -> Result<(), ModelDownloadError> {
    let final_path = spec.file_path(cache_dir, file);
    if std::fs::metadata(&final_path).is_ok_and(|meta| meta.is_file() && meta.len() == file.size) {
        if spec.marker_vouches(cache_dir, file) || hash_file(&final_path).map_err(storage)? == file.blake3 {
            progress(file.size);
            return Ok(());
        }
        // Same size, other content: not the pinned file.
        std::fs::remove_file(&final_path).map_err(storage)?;
    }
    let part = spec.part_path(cache_dir, file);
    if let Some(parent) = part.parent() {
        std::fs::create_dir_all(parent).map_err(storage)?;
    }
    let mut last_error = ModelDownloadError::Network(format!("{} did not download", file.path));
    for _ in 0..ATTEMPTS {
        if cancel.load(Ordering::SeqCst) {
            return Err(ModelDownloadError::Cancelled);
        }
        if file_len(&part) > file.size {
            std::fs::remove_file(&part).map_err(storage)?;
        }
        let have = file_len(&part);
        progress(have);
        if have < file.size {
            match request_file(spec, file, &part, have, fetch, cancel, progress) {
                Ok(()) => {}
                Err(ModelDownloadError::Network(reason)) => {
                    last_error = ModelDownloadError::Network(reason);
                    continue;
                }
                Err(other) => return Err(other),
            }
        }
        let have = file_len(&part);
        if have != file.size {
            last_error =
                ModelDownloadError::Network(format!("{} ended after {have} of {} bytes", file.path, file.size));
            continue;
        }
        if hash_file(&part).map_err(storage)? != file.blake3 {
            std::fs::remove_file(&part).map_err(storage)?;
            return Err(ModelDownloadError::Corrupt { file: file.path.to_string() });
        }
        if let Some(parent) = final_path.parent() {
            std::fs::create_dir_all(parent).map_err(storage)?;
        }
        std::fs::rename(&part, &final_path).map_err(storage)?;
        progress(file.size);
        return Ok(());
    }
    Err(last_error)
}

/// BLAKE3 hash of a file.
///
/// Input: the path. Returns the hash as lowercase hex, or the read error.
fn hash_file(path: &Path) -> std::io::Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = blake3::Hasher::new();
    let mut buffer = vec![0u8; 1 << 20];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hasher.finalize().to_hex().to_string())
}

/// Writes a body to the part file and watches the stop flag.
struct PartSink<'a> {
    /// The part file's path.
    path: &'a Path,
    /// The open file, once the reply has begun.
    file: Option<File>,
    /// Bytes of this file on disk.
    written: u64,
    /// The file's pinned size; no byte past it is written.
    size: u64,
    /// Value of `written` at the last progress report.
    reported: u64,
    /// Set to stop the download.
    cancel: &'a AtomicBool,
    /// True once the stop flag was seen.
    cancelled: bool,
    /// The write error that stopped the transfer, if any.
    failed: Option<String>,
    /// True once the body ran past the file's size.
    oversize: bool,
    /// Given the bytes of this file on disk.
    progress: &'a mut dyn FnMut(u64),
}

impl PartSink<'_> {
    /// Remember a storage failure and hand the error back.
    ///
    /// Input: the error. Returns it after noting its text.
    fn fail(&mut self, error: std::io::Error) -> std::io::Error {
        self.failed = Some(error.to_string());
        error
    }
}

impl FetchSink for PartSink<'_> {
    /// Open the part file: appending for a resumed reply, emptied otherwise.
    fn begin(&mut self, resumed: bool) -> std::io::Result<()> {
        let opened = if resumed {
            OpenOptions::new().create(true).append(true).open(self.path)
        } else {
            self.written = 0;
            self.reported = 0;
            File::create(self.path)
        };
        match opened {
            Ok(file) => {
                self.file = Some(file);
                Ok(())
            }
            Err(error) => Err(self.fail(error)),
        }
    }

    /// Append a chunk, report progress, stop when asked to.
    ///
    /// A chunk that would take the file past its pinned size is not written:
    /// the transfer stops with an error and the sink notes the overrun.
    fn write(&mut self, chunk: &[u8]) -> std::io::Result<()> {
        if self.cancel.load(Ordering::SeqCst) {
            self.cancelled = true;
            return Err(std::io::Error::other("stopped"));
        }
        if self.written.saturating_add(chunk.len() as u64) > self.size {
            self.oversize = true;
            return Err(std::io::Error::other("the reply is longer than the file"));
        }
        let Some(file) = self.file.as_mut() else {
            return Err(self.fail(std::io::Error::other("body before the reply began")));
        };
        if let Err(error) = file.write_all(chunk) {
            return Err(self.fail(error));
        }
        self.written += chunk.len() as u64;
        if self.written - self.reported >= PROGRESS_STEP {
            self.reported = self.written;
            (self.progress)(self.written);
        }
        Ok(())
    }
}

/// Whether a status is a redirect this module follows.
///
/// Input: the status code. Returns true for 301, 302, 303, 307 and 308.
fn is_redirect(status: u16) -> bool {
    matches!(status, 301 | 302 | 303 | 307 | 308)
}

/// GET one file into its part file, following redirects.
///
/// Inputs: the model, the file, the part path, the bytes already in it, the
/// fetcher, the stop flag and the per-file progress callback. Returns
/// `Ok(())` when a reply's body was written to its end (the caller checks
/// the size); a network error when the request failed or the range was not
/// accepted (the part is then emptied so the next try starts over); a
/// corrupt-file error, with the part removed, when the body ran past the
/// file's pinned size (the transfer is stopped at that point).
fn request_file(
    spec: &ModelSpec,
    file: &ModelFile,
    part: &Path,
    have: u64,
    fetch: &dyn ModelFetch,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(u64),
) -> Result<(), ModelDownloadError> {
    let mut url = spec.url(file);
    for _ in 0..=MAX_REDIRECTS {
        let mut sink = PartSink {
            path: part,
            file: None,
            written: have,
            size: file.size,
            reported: have,
            cancel,
            cancelled: false,
            failed: None,
            oversize: false,
            progress,
        };
        let outcome = fetch.fetch(&url, have, &mut sink);
        let PartSink { cancelled, failed, oversize, file: opened, .. } = sink;
        if let Some(opened) = opened {
            // Flush before the caller measures the file.
            opened.sync_all().map_err(storage)?;
        }
        if cancelled {
            return Err(ModelDownloadError::Cancelled);
        }
        if let Some(reason) = failed {
            return Err(ModelDownloadError::Storage(reason));
        }
        if oversize {
            // More bytes than the pinned size: not the expected file.
            std::fs::remove_file(part).map_err(storage)?;
            return Err(ModelDownloadError::Corrupt { file: file.path.to_string() });
        }
        let reply = outcome.map_err(ModelDownloadError::Network)?;
        if matches!(reply.status, 200 | 206) {
            return Ok(());
        }
        if is_redirect(reply.status) {
            let redirect =
                |reason: &str| ModelDownloadError::Redirect { file: file.path.to_string(), reason: reason.to_string() };
            let target = reply.location.ok_or_else(|| redirect("no Location"))?;
            if !target.starts_with("https://") {
                return Err(redirect("not https"));
            }
            url = target;
            continue;
        }
        if reply.status == 416 {
            // The part is longer than the server's file, or stale: start over.
            if part.exists() {
                std::fs::remove_file(part).map_err(storage)?;
            }
            return Err(ModelDownloadError::Network(format!("{} could not be continued", file.path)));
        }
        return Err(ModelDownloadError::Status { file: file.path.to_string(), status: reply.status });
    }
    Err(ModelDownloadError::Redirect { file: file.path.to_string(), reason: "too many redirects".to_string() })
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::sync::Mutex;

    use super::*;

    /// How the fake server answers one URL.
    #[derive(Clone)]
    enum Answer {
        /// Serve these bytes, honouring `Range`.
        Body(Vec<u8>),
        /// Serve these bytes from the start, ignoring `Range` (always 200).
        NoRange(Vec<u8>),
        /// Redirect with this status and `Location`.
        Redirect(u16, Option<String>),
        /// Answer with this status and no body.
        Status(u16),
        /// Serve only the first `usize` bytes after the offset, then fail.
        Cut(Vec<u8>, usize),
    }

    /// A [`ModelFetch`] that answers from a table and records every request.
    struct FakeFetch {
        /// URL to answer; a URL may change its answer after a request.
        answers: Mutex<HashMap<String, Vec<Answer>>>,
        /// Every `(url, offset)` requested, in order.
        requests: Mutex<Vec<(String, u64)>>,
        /// Set after this many body chunks were written, if given.
        cancel_after_chunks: Option<(usize, &'static AtomicBool)>,
    }

    impl FakeFetch {
        /// A server with no answers yet.
        fn new() -> Self {
            Self { answers: Mutex::new(HashMap::new()), requests: Mutex::new(Vec::new()), cancel_after_chunks: None }
        }

        /// Answer `url` with `answers` in turn; the last one repeats.
        fn on(&self, url: &str, answers: Vec<Answer>) {
            self.answers.lock().unwrap().insert(url.to_string(), answers);
        }

        /// The requests made so far.
        fn requests(&self) -> Vec<(String, u64)> {
            self.requests.lock().unwrap().clone()
        }
    }

    impl ModelFetch for FakeFetch {
        fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> Result<FetchReply, String> {
            self.requests.lock().unwrap().push((url.to_string(), offset));
            let answer = {
                let mut answers = self.answers.lock().unwrap();
                let Some(list) = answers.get_mut(url) else { return Ok(FetchReply { status: 404, location: None }) };
                if list.len() > 1 {
                    list.remove(0)
                } else {
                    list[0].clone()
                }
            };
            let mut send = |bytes: &[u8], resumed: bool| -> Result<(), String> {
                sink.begin(resumed).map_err(|e| e.to_string())?;
                for (index, chunk) in bytes.chunks(4).enumerate() {
                    if let Some((after, flag)) = self.cancel_after_chunks {
                        if index == after {
                            flag.store(true, Ordering::SeqCst);
                        }
                    }
                    sink.write(chunk).map_err(|e| e.to_string())?;
                }
                Ok(())
            };
            match answer {
                Answer::Body(bytes) => {
                    let offset = offset as usize;
                    if offset > bytes.len() {
                        return Ok(FetchReply { status: 416, location: None });
                    }
                    send(&bytes[offset..], offset > 0)?;
                    Ok(FetchReply { status: if offset > 0 { 206 } else { 200 }, location: None })
                }
                Answer::NoRange(bytes) => {
                    send(&bytes, false)?;
                    Ok(FetchReply { status: 200, location: None })
                }
                Answer::Redirect(status, location) => Ok(FetchReply { status, location }),
                Answer::Status(status) => Ok(FetchReply { status, location: None }),
                Answer::Cut(bytes, keep) => {
                    let offset = offset as usize;
                    let end = (offset + keep).min(bytes.len());
                    send(&bytes[offset..end], offset > 0)?;
                    Err("connection reset".to_string())
                }
            }
        }
    }

    /// Contents of the two test files.
    const SMALL: &[u8] = b"{\"a\":1}";
    const BIG: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyz";

    /// A two-file model whose hashes match [`SMALL`] and [`BIG`].
    fn spec() -> ModelSpec {
        let hash =
            |bytes: &[u8]| -> &'static str { Box::leak(blake3::hash(bytes).to_hex().to_string().into_boxed_str()) };
        let files: &'static [ModelFile] = Box::leak(Box::new([
            ModelFile { path: "config.json", size: SMALL.len() as u64, blake3: hash(SMALL) },
            ModelFile { path: "onnx/model.onnx", size: BIG.len() as u64, blake3: hash(BIG) },
        ]));
        ModelSpec { repo_dir: "models--test", revision: "rev1", base_url: "https://hub.example/r/rev1/", files }
    }

    /// A server that has both files at their pinned addresses.
    fn server() -> FakeFetch {
        let fetch = FakeFetch::new();
        fetch.on("https://hub.example/r/rev1/config.json", vec![Answer::Body(SMALL.to_vec())]);
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Body(BIG.to_vec())]);
        fetch
    }

    /// Run a download and collect the progress reports.
    fn run(
        spec: &ModelSpec,
        cache: &Path,
        fetch: &FakeFetch,
        cancel: &AtomicBool,
    ) -> (Result<(), ModelDownloadError>, Vec<u64>) {
        let mut seen = Vec::new();
        let result = download_model(spec, cache, fetch, cancel, &mut |p| {
            assert_eq!(p.total, spec.total_size());
            seen.push(p.done);
        });
        (result, seen)
    }

    /// A fresh download writes the snapshot and the ref, and reports progress up to the total.
    #[test]
    fn downloads_into_the_cache_layout() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        let (result, seen) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert_eq!(result, Ok(()));
        assert!(spec.is_ready(dir.path()));
        assert_eq!(std::fs::read(spec.file_path(dir.path(), &spec.files[1])).unwrap(), BIG);
        assert_eq!(std::fs::read_to_string(spec.ref_path(dir.path())).unwrap(), "rev1");
        assert!(!spec.part_path(dir.path(), &spec.files[1]).exists());
        assert!(seen.windows(2).all(|w| w[0] <= w[1]), "progress never goes back: {seen:?}");
        assert_eq!(seen.last(), Some(&spec.total_size()));
    }

    /// A model that is already complete is not fetched again.
    #[test]
    fn ready_model_fetches_nothing() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0.unwrap();
        let before = fetch.requests().len();
        let (result, seen) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert_eq!(result, Ok(()));
        assert_eq!(fetch.requests().len(), before);
        assert_eq!(seen, vec![spec.total_size()]);
    }

    /// A part left by an earlier run is continued with a range request.
    #[test]
    fn continues_a_partial_file() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let part = spec.part_path(dir.path(), &spec.files[1]);
        std::fs::create_dir_all(part.parent().unwrap()).unwrap();
        std::fs::write(&part, &BIG[..10]).unwrap();
        let fetch = server();
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        assert!(fetch.requests().contains(&("https://hub.example/r/rev1/onnx/model.onnx".to_string(), 10)));
        assert_eq!(std::fs::read(spec.file_path(dir.path(), &spec.files[1])).unwrap(), BIG);
    }

    /// A connection that drops is retried from the bytes already written.
    #[test]
    fn retries_a_dropped_connection_from_where_it_stopped() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        fetch.on(
            "https://hub.example/r/rev1/onnx/model.onnx",
            vec![Answer::Cut(BIG.to_vec(), 8), Answer::Body(BIG.to_vec())],
        );
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        let big: Vec<u64> = fetch
            .requests()
            .into_iter()
            .filter(|(url, _)| url.ends_with("model.onnx"))
            .map(|(_, offset)| offset)
            .collect();
        assert_eq!(big, vec![0, 8]);
        assert!(spec.is_ready(dir.path()));
    }

    /// A connection that keeps dropping ends as a network error and keeps the part.
    #[test]
    fn gives_up_after_three_tries_and_keeps_the_part() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Cut(BIG.to_vec(), 4)]);
        let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert!(matches!(result, Err(ModelDownloadError::Network(_))), "{result:?}");
        assert_eq!(file_len(&spec.part_path(dir.path(), &spec.files[1])), 12);
        assert!(!spec.is_ready(dir.path()));
    }

    /// A server that ignores the range restarts the file instead of appending.
    #[test]
    fn restarts_when_the_range_is_ignored() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let part = spec.part_path(dir.path(), &spec.files[1]);
        std::fs::create_dir_all(part.parent().unwrap()).unwrap();
        std::fs::write(&part, &BIG[..10]).unwrap();
        let fetch = server();
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::NoRange(BIG.to_vec())]);
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        assert_eq!(std::fs::read(spec.file_path(dir.path(), &spec.files[1])).unwrap(), BIG);
    }

    /// A stale part the server cannot continue (416) is dropped and fetched again.
    #[test]
    fn starts_over_after_range_not_satisfiable() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Status(416), Answer::Body(BIG.to_vec())]);
        let part = spec.part_path(dir.path(), &spec.files[1]);
        std::fs::create_dir_all(part.parent().unwrap()).unwrap();
        std::fs::write(&part, &BIG[..10]).unwrap();
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        assert!(spec.is_ready(dir.path()));
    }

    /// Redirects to HTTPS are followed; the offset is kept.
    #[test]
    fn follows_https_redirects() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        fetch.on(
            "https://hub.example/r/rev1/onnx/model.onnx",
            vec![Answer::Redirect(302, Some("https://cdn.example/blob".to_string()))],
        );
        fetch.on("https://cdn.example/blob", vec![Answer::Body(BIG.to_vec())]);
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        assert!(spec.is_ready(dir.path()));
    }

    /// A redirect to plain HTTP, without a target, or in a loop is refused.
    #[test]
    fn refuses_bad_redirects() {
        let spec = spec();
        for (answers, reason) in [
            (vec![Answer::Redirect(302, Some("http://cdn.example/blob".to_string()))], "not https"),
            (vec![Answer::Redirect(307, None)], "no Location"),
            (
                vec![Answer::Redirect(302, Some("https://hub.example/r/rev1/onnx/model.onnx".to_string()))],
                "too many redirects",
            ),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let fetch = server();
            fetch.on("https://hub.example/r/rev1/onnx/model.onnx", answers);
            let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
            assert_eq!(
                result,
                Err(ModelDownloadError::Redirect { file: "onnx/model.onnx".to_string(), reason: reason.to_string() })
            );
            assert!(!spec.is_ready(dir.path()));
        }
    }

    /// A file with the right size but other content is removed and reported.
    #[test]
    fn damaged_file_is_removed() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        let mut wrong = BIG.to_vec();
        wrong[3] = b'!';
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Body(wrong)]);
        let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert_eq!(result, Err(ModelDownloadError::Corrupt { file: "onnx/model.onnx".to_string() }));
        assert!(!spec.part_path(dir.path(), &spec.files[1]).exists());
        assert!(!spec.is_ready(dir.path()));
    }

    /// A body longer than the pinned size is cut off at the size and not accepted.
    #[test]
    fn oversized_body_is_cut_off_and_removed() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        let mut longer = BIG.to_vec();
        longer.extend_from_slice(b"extra bytes");
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Body(longer)]);
        let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert_eq!(result, Err(ModelDownloadError::Corrupt { file: "onnx/model.onnx".to_string() }));
        assert!(!spec.part_path(dir.path(), &spec.files[1]).exists());
        assert!(!spec.file_path(dir.path(), &spec.files[1]).exists());
        assert!(!spec.is_ready(dir.path()));
    }

    /// The sink refuses the chunk that would take the file past its size.
    #[test]
    fn sink_never_writes_past_the_size() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("f.part");
        let cancel = AtomicBool::new(false);
        let mut progress = |_: u64| {};
        let mut sink = PartSink {
            path: &path,
            file: None,
            written: 0,
            size: 8,
            reported: 0,
            cancel: &cancel,
            cancelled: false,
            failed: None,
            oversize: false,
            progress: &mut progress,
        };
        sink.begin(false).unwrap();
        sink.write(b"0123").unwrap();
        sink.write(b"4567").unwrap();
        assert!(sink.write(b"8").is_err());
        assert!(sink.oversize);
        drop(sink);
        assert_eq!(std::fs::read(&path).unwrap(), b"01234567");
    }

    /// A status that is not a success is reported with the file.
    #[test]
    fn reports_a_refusing_server() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        fetch.on("https://hub.example/r/rev1/onnx/model.onnx", vec![Answer::Status(503)]);
        let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(false));
        assert_eq!(result, Err(ModelDownloadError::Status { file: "onnx/model.onnx".to_string(), status: 503 }));
    }

    /// Stopping keeps what was written, and the next run finishes the model.
    #[test]
    fn stopping_keeps_the_part_for_the_next_run() {
        static CANCEL: AtomicBool = AtomicBool::new(false);
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let mut fetch = server();
        // The small file is two chunks; the flag is set on the big file's third.
        fetch.cancel_after_chunks = Some((2, &CANCEL));
        fetch.on("https://hub.example/r/rev1/config.json", vec![Answer::Body(SMALL[..4].to_vec())]);
        let spec_small_first: ModelSpec = {
            let hash: &'static str = Box::leak(blake3::hash(&SMALL[..4]).to_hex().to_string().into_boxed_str());
            let files: &'static [ModelFile] =
                Box::leak(Box::new([ModelFile { path: "config.json", size: 4, blake3: hash }, spec.files[1]]));
            ModelSpec { files, ..spec }
        };
        let (result, _) = run(&spec_small_first, dir.path(), &fetch, &CANCEL);
        assert_eq!(result, Err(ModelDownloadError::Cancelled));
        assert_eq!(file_len(&spec_small_first.part_path(dir.path(), &spec.files[1])), 8);
        assert!(!spec_small_first.is_ready(dir.path()));

        CANCEL.store(false, Ordering::SeqCst);
        fetch.cancel_after_chunks = None;
        assert_eq!(run(&spec_small_first, dir.path(), &fetch, &CANCEL).0, Ok(()));
        assert!(spec_small_first.is_ready(dir.path()));
    }

    /// A final file of the right size but other content, with no record that
    /// it was checked, is hashed, dropped and fetched again.
    #[test]
    fn same_size_wrong_final_file_is_fetched_again() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let path = spec.file_path(dir.path(), &spec.files[1]);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut wrong = BIG.to_vec();
        wrong[0] = b'!';
        std::fs::write(&path, &wrong).unwrap();
        let fetch = server();
        assert_eq!(run(&spec, dir.path(), &fetch, &AtomicBool::new(false)).0, Ok(()));
        assert!(fetch.requests().iter().any(|(url, _)| url.ends_with("model.onnx")), "fetched again");
        assert_eq!(std::fs::read(&path).unwrap(), BIG);
    }

    /// Run [`verify_or_download_model`] and report whether it succeeded.
    fn verify_run(spec: &ModelSpec, cache: &Path, fetch: &FakeFetch) -> Result<(), ModelDownloadError> {
        verify_or_download_model(spec, cache, fetch, &AtomicBool::new(false), &mut |p| {
            assert_eq!(p.total, spec.total_size());
        })
    }

    /// Put both files of the pinned commit and `refs/main` in place, as an
    /// earlier build of the downloader left them (no record of checks).
    fn place_files(spec: &ModelSpec, cache: &Path) {
        for (file, body) in spec.files.iter().zip([SMALL, BIG]) {
            let path = spec.file_path(cache, file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, body).unwrap();
        }
        write_ref(&spec.ref_path(cache), spec.revision).unwrap();
    }

    /// A download records the checked files, so the model is verified.
    #[test]
    fn a_download_records_the_checked_files() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        assert!(!spec.is_verified(dir.path()));
        run(&spec, dir.path(), &server(), &AtomicBool::new(false)).0.unwrap();
        assert!(spec.is_verified(dir.path()));
    }

    /// A verified model is not hashed or fetched again.
    #[test]
    fn verified_model_makes_no_request() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        run(&spec, dir.path(), &server(), &AtomicBool::new(false)).0.unwrap();
        let refusing = FakeFetch::new();
        assert_eq!(verify_run(&spec, dir.path(), &refusing), Ok(()));
        assert!(refusing.requests().is_empty());
    }

    /// Complete files without a record are hashed once, without any request,
    /// and recorded.
    #[test]
    fn unrecorded_complete_files_are_hashed_not_fetched() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        place_files(&spec, dir.path());
        assert!(spec.is_ready(dir.path()));
        assert!(!spec.is_verified(dir.path()));
        let refusing = FakeFetch::new();
        assert_eq!(verify_run(&spec, dir.path(), &refusing), Ok(()));
        assert!(refusing.requests().is_empty());
        assert!(spec.is_verified(dir.path()));
    }

    /// A same-size file with other content and no record is caught by its
    /// hash and fetched again.
    #[test]
    fn verification_catches_a_same_size_wrong_file() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        place_files(&spec, dir.path());
        let path = spec.file_path(dir.path(), &spec.files[1]);
        let mut wrong = BIG.to_vec();
        wrong[5] = b'!';
        std::fs::write(&path, &wrong).unwrap();
        let fetch = server();
        assert_eq!(verify_run(&spec, dir.path(), &fetch), Ok(()));
        assert_eq!(fetch.requests(), vec![("https://hub.example/r/rev1/onnx/model.onnx".to_string(), 0)]);
        assert_eq!(std::fs::read(&path).unwrap(), BIG);
        assert!(spec.is_verified(dir.path()));
    }

    /// The record is honoured while a file keeps its size and time, and a
    /// file whose time changed is hashed again.
    #[test]
    fn the_record_is_honoured_until_a_file_changes() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        run(&spec, dir.path(), &server(), &AtomicBool::new(false)).0.unwrap();
        let path = spec.file_path(dir.path(), &spec.files[1]);
        let recorded = std::fs::metadata(&path).unwrap().modified().unwrap();

        // Same size and time: the record vouches, nothing is hashed or fetched.
        let mut wrong = BIG.to_vec();
        wrong[5] = b'!';
        std::fs::write(&path, &wrong).unwrap();
        std::fs::File::options().write(true).open(&path).unwrap().set_modified(recorded).unwrap();
        let refusing = FakeFetch::new();
        assert_eq!(verify_run(&spec, dir.path(), &refusing), Ok(()));
        assert!(refusing.requests().is_empty());

        // Another time: the record no longer vouches, the hash catches it.
        let later = recorded + std::time::Duration::from_secs(60);
        std::fs::File::options().write(true).open(&path).unwrap().set_modified(later).unwrap();
        assert!(!spec.is_verified(dir.path()));
        let fetch = server();
        assert_eq!(verify_run(&spec, dir.path(), &fetch), Ok(()));
        assert_eq!(fetch.requests().len(), 1);
        assert_eq!(std::fs::read(&path).unwrap(), BIG);
    }

    /// A ready cache of another commit is enough for `download_model` but
    /// not for `verify_or_download_model`, which fetches the pinned commit.
    #[test]
    fn another_commit_is_replaced_by_the_pinned_one_only_when_verifying() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let old = spec.repo_path(dir.path()).join("snapshots").join("old");
        std::fs::create_dir_all(old.join("onnx")).unwrap();
        std::fs::write(old.join("config.json"), b"1").unwrap();
        std::fs::write(old.join("onnx").join("model.onnx"), b"1").unwrap();
        write_ref(&spec.ref_path(dir.path()), "old").unwrap();
        assert!(spec.is_ready(dir.path()));

        let refusing = FakeFetch::new();
        assert_eq!(run(&spec, dir.path(), &refusing, &AtomicBool::new(false)).0, Ok(()));
        assert!(refusing.requests().is_empty(), "the app's download takes the older commit as it is");

        let fetch = server();
        assert_eq!(verify_run(&spec, dir.path(), &fetch), Ok(()));
        assert_eq!(fetch.requests().len(), 2);
        assert_eq!(std::fs::read_to_string(spec.ref_path(dir.path())).unwrap(), "rev1");
        assert!(spec.is_verified(dir.path()));
    }

    /// Complete files of the pinned commit without a record are hashed and
    /// recorded in place, with no fetcher at all; afterwards only the record
    /// is read.
    #[test]
    fn complete_unrecorded_files_are_verified_on_disk() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        place_files(&spec, dir.path());
        assert!(!spec.is_verified(dir.path()));
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(true));
        assert!(spec.is_verified(dir.path()));
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(true));
    }

    /// A same-size file with other content is not verified, and is removed
    /// so the next check does not hash it again and a download fetches it.
    #[test]
    fn a_same_size_wrong_file_fails_verification_on_disk() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        place_files(&spec, dir.path());
        let path = spec.file_path(dir.path(), &spec.files[1]);
        let mut wrong = BIG.to_vec();
        wrong[5] = b'!';
        std::fs::write(&path, &wrong).unwrap();
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(false));
        assert!(!path.exists());
        assert!(!spec.is_verified(dir.path()));
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(false));
    }

    /// A cache of another commit, or an incomplete one, is not verified and
    /// is left as it is.
    #[test]
    fn another_commit_or_missing_files_fail_verification_on_disk() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(false), "empty cache");
        let old = spec.repo_path(dir.path()).join("snapshots").join("old");
        std::fs::create_dir_all(old.join("onnx")).unwrap();
        std::fs::write(old.join("config.json"), SMALL).unwrap();
        std::fs::write(old.join("onnx").join("model.onnx"), BIG).unwrap();
        write_ref(&spec.ref_path(dir.path()), "old").unwrap();
        assert!(spec.is_ready(dir.path()));
        assert_eq!(verify_model_on_disk(&spec, dir.path()), Ok(false));
        assert_eq!(std::fs::read_to_string(spec.ref_path(dir.path())).unwrap(), "old", "left as it was");
    }

    /// A stop requested before anything starts fetches nothing.
    #[test]
    fn stopped_before_starting() {
        let spec = spec();
        let dir = tempfile::tempdir().unwrap();
        let fetch = server();
        let (result, _) = run(&spec, dir.path(), &fetch, &AtomicBool::new(true));
        assert_eq!(result, Err(ModelDownloadError::Cancelled));
        assert!(fetch.requests().is_empty());
    }
}
