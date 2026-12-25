//! Search by meaning across the bridge: the switch and the model download.
//!
//! The app opens the core able to search by meaning and decides with
//! [`Rimu::set_search_by_meaning`] whether it is used. It is used only while
//! the embedding model of the pinned commit is on disk with every file
//! verified against its hash, so the model is never fetched behind the
//! user's back and only checked bytes are loaded (from disk, never through
//! `hf-hub`): the app downloads it with [`Rimu::download_search_model`]
//! after the user agreed, from addresses pinned to one commit (see
//! `rimu_embed::E5_SMALL`), and switches search by meaning on when the
//! download is done. See "Search model" in `docs/architecture.md`.

use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

use rimu_embed::{
    verify_model_on_disk, verify_or_download_model, FetchReply, FetchSink, ModelDownloadError, ModelDownloadProgress,
    ModelFetch, ModelSpec, E5_SMALL,
};
use rimu_net::{DownloadSink, UreqDownload};

use crate::{Result, Rimu, RimuError, MODELS_DIR};

/// Told how far the model download is. Called on the downloading thread.
#[uniffi::export(callback_interface)]
pub trait SearchModelListener: Send + Sync {
    /// Bytes on disk so far and the size of the whole model.
    fn on_progress(&self, done_bytes: u64, total_bytes: u64);
}

/// How a model download ended without an error.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SearchModelDownload {
    /// The model is complete on disk.
    Ready,
    /// [`Rimu::stop_search_model_download`] stopped it; what was downloaded
    /// is kept and the next download continues from there.
    Stopped,
}

/// [`ModelFetch`] over the real HTTPS client.
struct NetFetch {
    /// The streaming client.
    client: UreqDownload,
}

/// Hands a [`DownloadSink`]'s calls to a [`FetchSink`].
struct SinkAdapter<'a> {
    /// Where the body goes.
    inner: &'a mut dyn FetchSink,
}

impl DownloadSink for SinkAdapter<'_> {
    fn begin(&mut self, resumed: bool) -> std::io::Result<()> {
        self.inner.begin(resumed)
    }

    fn write(&mut self, chunk: &[u8]) -> std::io::Result<()> {
        self.inner.write(chunk)
    }
}

impl ModelFetch for NetFetch {
    /// One checked HTTPS GET, streamed into the sink.
    fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> std::result::Result<FetchReply, String> {
        let reply = self.client.get(url, offset, &mut SinkAdapter { inner: sink }).map_err(|e| e.to_string())?;
        Ok(FetchReply { status: reply.status, location: reply.location })
    }
}

/// Folder of embedding models inside a data directory.
///
/// Input: the data directory. Returns `<data>/models`.
pub(crate) fn models_dir(data_dir: &Path) -> PathBuf {
    data_dir.join(MODELS_DIR)
}

/// Group a download error for the app.
///
/// Input: the error (never `Cancelled`, which is not an error across the
/// bridge). Returns `Storage` for a disk failure and `Network` otherwise.
fn download_error(error: ModelDownloadError) -> RimuError {
    let message = error.to_string();
    match error {
        ModelDownloadError::Storage(_) => RimuError::Storage { message },
        ModelDownloadError::Cancelled
        | ModelDownloadError::Network(_)
        | ModelDownloadError::Status { .. }
        | ModelDownloadError::Redirect { .. }
        | ModelDownloadError::Corrupt { .. } => RimuError::Network { message },
    }
}

impl Rimu {
    /// Download a model with a given fetcher; the body of
    /// [`Rimu::download_search_model`], separate so tests can use a small
    /// model and a fake server.
    ///
    /// Inputs: the model, the fetcher and the listener. Returns how it
    /// ended; `Invalid` when a download is already running.
    pub(crate) fn download_model_with(
        &self,
        spec: &ModelSpec,
        fetch: &dyn ModelFetch,
        listener: &dyn SearchModelListener,
    ) -> Result<SearchModelDownload> {
        let Ok(_running) = self.model_download.try_lock() else {
            return Err(RimuError::Invalid { message: "The search model is already downloading.".to_string() });
        };
        self.model_download_stop.store(false, Ordering::SeqCst);
        let mut report = |progress: ModelDownloadProgress| listener.on_progress(progress.done, progress.total);
        let models = models_dir(&self.data_dir);
        match verify_or_download_model(spec, &models, fetch, &self.model_download_stop, &mut report) {
            Ok(()) => Ok(SearchModelDownload::Ready),
            Err(ModelDownloadError::Cancelled) => Ok(SearchModelDownload::Stopped),
            Err(error) => {
                tracing::warn!(%error, "search model download failed");
                Err(download_error(error))
            }
        }
    }

    /// Whether a model is ready to load; the body of
    /// [`Rimu::search_model_ready`], separate so tests can use a small model.
    ///
    /// Behavior: true when the pinned commit is
    /// [verified](ModelSpec::is_verified). Otherwise, unless a download is
    /// running (it is writing these files and verifies them itself), the
    /// files of the pinned commit on disk are verified in place without any
    /// network (`rimu_embed::verify_model_on_disk`): a complete, correct
    /// model an earlier build downloaded is hashed once and recorded, a file
    /// with the wrong content is removed, and a cache of another commit is
    /// not used. Input: the model. Returns whether it is verified now.
    pub(crate) fn model_ready_with(&self, spec: &ModelSpec) -> bool {
        let models = models_dir(&self.data_dir);
        if spec.is_verified(&models) {
            return true;
        }
        let Ok(_idle) = self.model_download.try_lock() else { return false };
        match verify_model_on_disk(spec, &models) {
            Ok(verified) => verified,
            Err(error) => {
                tracing::warn!(%error, "could not check the search model on disk");
                false
            }
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Whether the embedding model is on disk and verified.
    ///
    /// The model must be the pinned commit with every file matching its
    /// hash. Files an earlier build downloaded without recording that check
    /// are hashed here once (a second or two, so call it off the main
    /// thread); a cache of another commit does not count. Returns true when
    /// search by meaning can run without a download.
    pub fn search_model_ready(&self) -> bool {
        self.model_ready_with(&E5_SMALL)
    }

    /// Size of the embedding model.
    ///
    /// Returns the bytes a full download fetches (about 487 MB).
    pub fn search_model_size(&self) -> u64 {
        E5_SMALL.total_size()
    }

    /// Download the embedding model into the data directory.
    ///
    /// Blocks until the download ends, so call it from a background thread.
    /// Files come over HTTPS from addresses pinned to one commit, continue
    /// from where an earlier download stopped, and are checked against
    /// their known hashes before use. Nothing about the user or their mail
    /// is sent. Input: a listener told the progress (about every 256 KB).
    /// Only the pinned commit is accepted: files of it already on disk are
    /// kept when their hashes match (without any request), a cache of
    /// another commit is replaced. Returns `Ready` when the model is
    /// complete and verified (at once when it already was) or `Stopped` after
    /// [`Rimu::stop_search_model_download`]; a `Network` error when the
    /// download failed after its retries, `Storage` when the disk did, and
    /// `Invalid` when a download is already running. Does not switch search
    /// by meaning on: call [`Rimu::set_search_by_meaning`] afterwards.
    pub fn download_search_model(&self, listener: Box<dyn SearchModelListener>) -> Result<SearchModelDownload> {
        let fetch = NetFetch { client: UreqDownload::new() };
        self.download_model_with(&E5_SMALL, &fetch, listener.as_ref())
    }

    /// Ask a running model download to stop.
    ///
    /// The download returns `Stopped` within one chunk; partial files stay
    /// for the next download. Does nothing when none is running.
    pub fn stop_search_model_download(&self) {
        self.model_download_stop.store(true, Ordering::SeqCst);
    }

    /// Switch search by meaning on or off.
    ///
    /// Input: whether the user wants it. It is switched on only when the
    /// model is on disk and verified ([`Rimu::search_model_ready`], which may
    /// hash it once), so the model is never downloaded by a search or by
    /// background indexing. Off, nothing is embedded and
    /// searches match by words only; vectors already made are kept. Returns
    /// whether search by meaning is on afterwards.
    pub fn set_search_by_meaning(&self, enabled: bool) -> bool {
        self.core.set_semantic_active(enabled && self.search_model_ready())
    }

    /// Whether search by meaning is on.
    ///
    /// Returns true when the core embeds mail and mixes matches by meaning
    /// into searches.
    pub fn search_by_meaning(&self) -> bool {
        self.core.semantic_active()
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use rimu_embed::ModelFile;

    use super::*;

    /// A fake server with one small file; can fail or wait for a stop.
    struct OneFile {
        /// The file's bytes.
        body: &'static [u8],
        /// Answer with this status instead of the body, if set.
        status: Option<u16>,
        /// The object to stop after the first chunk, if set.
        stop: Option<std::sync::Arc<Rimu>>,
    }

    impl ModelFetch for OneFile {
        fn fetch(&self, _url: &str, offset: u64, sink: &mut dyn FetchSink) -> std::result::Result<FetchReply, String> {
            if let Some(status) = self.status {
                return Ok(FetchReply { status, location: None });
            }
            sink.begin(offset > 0).map_err(|e| e.to_string())?;
            for chunk in self.body[offset as usize..].chunks(3) {
                sink.write(chunk).map_err(|e| e.to_string())?;
                if let Some(rimu) = &self.stop {
                    rimu.stop_search_model_download();
                }
            }
            Ok(FetchReply { status: if offset > 0 { 206 } else { 200 }, location: None })
        }
    }

    /// Records the progress it is told.
    #[derive(Default)]
    struct Seen(Mutex<Vec<(u64, u64)>>);

    impl SearchModelListener for Seen {
        fn on_progress(&self, done_bytes: u64, total_bytes: u64) {
            self.0.lock().unwrap().push((done_bytes, total_bytes));
        }
    }

    /// A one-file model whose hash matches `body`.
    fn spec(body: &'static [u8]) -> ModelSpec {
        let hash: &'static str = Box::leak(blake3::hash(body).to_hex().to_string().into_boxed_str());
        let files: &'static [ModelFile] =
            Box::leak(Box::new([ModelFile { path: "onnx/model.onnx", size: body.len() as u64, blake3: hash }]));
        ModelSpec { repo_dir: "models--test", revision: "rev1", base_url: "https://hub.example/r/rev1/", files }
    }

    /// Open a core that can search by meaning in a fresh directory.
    fn open() -> (tempfile::TempDir, std::sync::Arc<Rimu>) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), true).unwrap();
        (dir, rimu)
    }

    /// Close a core so that its directory can be opened again.
    ///
    /// Input: the only handle to the core. Returns once the background threads
    /// started at open have let go of it too: until then the index is locked.
    /// Panics if that takes more than 30 seconds.
    fn close(rimu: std::sync::Arc<Rimu>) {
        let core = std::sync::Arc::downgrade(&rimu.core);
        drop(rimu);
        for _ in 0..3000 {
            if core.strong_count() == 0 {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        panic!("the core is still in use");
    }

    /// Without the model, search by meaning stays off whatever is asked.
    #[test]
    fn stays_off_without_the_model() {
        let (_dir, rimu) = open();
        assert!(!rimu.search_model_ready());
        assert!(!rimu.search_by_meaning(), "off after opening without a model");
        assert!(!rimu.set_search_by_meaning(true));
        assert!(!rimu.search_by_meaning());
        assert_eq!(rimu.search_model_size(), 487_352_505);
    }

    /// Write the record of checked files for the files of `spec` as they
    /// are now, as `rimu_embed` does after their hashes matched (format:
    /// the commit, then `<path>\t<size>\t<seconds>.<nanoseconds>` per file).
    /// Lets a test stand sparse files in for the real 487 MB model.
    fn vouch_for(spec: &ModelSpec, models: &Path) {
        let mut record = format!("{}\n", spec.revision);
        for file in spec.files {
            let meta = std::fs::metadata(spec.file_path(models, file)).unwrap();
            let time = meta.modified().unwrap().duration_since(std::time::UNIX_EPOCH).unwrap();
            record.push_str(&format!("{}\t{}\t{}.{:09}\n", file.path, meta.len(), time.as_secs(), time.subsec_nanos()));
        }
        std::fs::write(spec.marker_path(models), record).unwrap();
    }

    /// With the model on disk and verified the switch works both ways, and
    /// a core opened later starts switched on.
    #[test]
    fn switches_with_the_model_on_disk() {
        let (dir, rimu) = open();
        let models = models_dir(dir.path());
        for file in E5_SMALL.files {
            let path = E5_SMALL.file_path(&models, file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            // Sparse, and vouched for by a record written here: hashing is
            // tested with a small model below.
            std::fs::File::create(&path).unwrap().set_len(file.size).unwrap();
        }
        std::fs::create_dir_all(E5_SMALL.ref_path(&models).parent().unwrap()).unwrap();
        std::fs::write(E5_SMALL.ref_path(&models), E5_SMALL.revision).unwrap();
        vouch_for(&E5_SMALL, &models);

        assert!(rimu.search_model_ready());
        assert!(!rimu.search_by_meaning(), "not switched on by the files appearing");
        assert!(rimu.set_search_by_meaning(true));
        assert!(rimu.search_by_meaning());
        assert!(!rimu.set_search_by_meaning(false));
        assert!(!rimu.search_by_meaning());

        close(rimu);
        let again = Rimu::open(dir.path().to_string_lossy().into_owned(), true).unwrap();
        assert!(again.search_by_meaning(), "on at open when the model is complete");
    }

    /// A download that completes is `Ready`, reports progress up to the
    /// total, and a second one asks the server nothing.
    #[test]
    fn a_complete_download_is_ready() {
        let (dir, rimu) = open();
        let model = spec(b"0123456789abcdef");
        let fetch = OneFile { body: b"0123456789abcdef", status: None, stop: None };
        let seen = Seen::default();
        assert_eq!(rimu.download_model_with(&model, &fetch, &seen).unwrap(), SearchModelDownload::Ready);
        assert!(model.is_ready(&models_dir(dir.path())));
        assert_eq!(seen.0.lock().unwrap().last(), Some(&(16, 16)));

        let refusing = OneFile { body: b"", status: Some(500), stop: None };
        assert_eq!(rimu.download_model_with(&model, &refusing, &Seen::default()).unwrap(), SearchModelDownload::Ready);
    }

    /// The real model from the real server, end to end: download (or find
    /// it complete), switch search by meaning on, embed a message.
    ///
    /// Fetches 487 MB the first time: run with `RIMU_TEST_DOWNLOAD=<an empty
    /// or earlier used directory> cargo test -p rimu-ffi --release
    /// real_search_model -- --ignored --nocapture`. Run it a second time
    /// with the network denied to see that a complete model loads offline.
    #[test]
    #[ignore]
    fn real_search_model_downloads_and_embeds() {
        /// Prints progress every 50 MB.
        struct Print(Mutex<u64>);
        impl SearchModelListener for Print {
            fn on_progress(&self, done_bytes: u64, total_bytes: u64) {
                let mut last = self.0.lock().unwrap();
                if done_bytes == total_bytes || done_bytes >= *last + 50_000_000 {
                    *last = done_bytes;
                    println!("{done_bytes} of {total_bytes}");
                }
            }
        }
        let dir = std::env::var("RIMU_TEST_DOWNLOAD").expect("set RIMU_TEST_DOWNLOAD to a directory");
        let rimu = Rimu::open(dir.clone(), true).unwrap();
        let started = std::time::Instant::now();
        let outcome = rimu.download_search_model(Box::new(Print(Mutex::new(0)))).unwrap();
        println!("download: {outcome:?} in {:?}", started.elapsed());
        assert_eq!(outcome, SearchModelDownload::Ready);
        assert!(rimu.search_model_ready());
        assert!(rimu.set_search_by_meaning(true));

        let store = rimu.core.store();
        let account = match store.accounts().unwrap().first() {
            Some(account) => account.id,
            None => store.add_account("me@example.com", "Me").unwrap(),
        };
        let inbox = store.upsert_mailbox(account, "INBOX", Some(rimu_store::MailboxRole::Inbox)).unwrap();
        let uid = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as u32;
        let raw = format!(
            "Message-ID: <{uid}@x>\r\nFrom: a@example.com\r\nSubject: Trip\r\n\r\nYour flight departs at noon.\r\n"
        );
        let location = rimu_store::Location { mailbox: inbox, uid, flags: rimu_store::Flags::default(), modseq: None };
        rimu.core.ingest(&location, raw.as_bytes()).unwrap();
        while rimu.core.index_pending(100).unwrap() > 0 {}
        let step = rimu.embed_step(8).unwrap();
        println!("embedded {} (remaining {})", step.embedded, step.remaining);
        assert!(step.embedded >= 1, "the downloaded model loads and embeds");
    }

    /// Put `body` in place as the one file of `model` under `commit`, with
    /// `refs/main` naming that commit, as an earlier build left it (no
    /// record of checks).
    fn place(model: &ModelSpec, models: &Path, commit: &str, body: &[u8]) {
        let path = model.repo_path(models).join("snapshots").join(commit).join("onnx").join("model.onnx");
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, body).unwrap();
        std::fs::create_dir_all(model.ref_path(models).parent().unwrap()).unwrap();
        std::fs::write(model.ref_path(models), commit).unwrap();
    }

    /// Readiness is the pinned commit with every file verified: complete,
    /// correct files without a record are hashed once (no fetcher exists on
    /// this path) and recorded; a same-size file with other content and a
    /// cache of an older commit are not ready.
    #[test]
    fn readiness_needs_the_pinned_files_verified() {
        let (dir, rimu) = open();
        let models = models_dir(dir.path());
        let model = spec(b"0123456789abcdef");
        assert!(!rimu.model_ready_with(&model), "empty cache");

        place(&model, &models, "old", b"0123456789abcdef");
        assert!(model.is_ready(&models), "complete, of another commit");
        assert!(!rimu.model_ready_with(&model), "an older commit is not used");

        place(&model, &models, "rev1", b"0123456789abcdeX");
        assert!(model.is_ready(&models), "the right size");
        assert!(!rimu.model_ready_with(&model), "same size, other content");
        assert!(!model.is_verified(&models));

        place(&model, &models, "rev1", b"0123456789abcdef");
        assert!(!model.is_verified(&models), "no record yet");
        assert!(rimu.model_ready_with(&model), "hashed and found right");
        assert!(model.is_verified(&models), "the record is written");
        assert!(rimu.model_ready_with(&model));
    }

    /// While a download runs, readiness does not hash the files it is
    /// writing: it answers from the record alone.
    #[test]
    fn readiness_waits_for_a_running_download() {
        let (dir, rimu) = open();
        let models = models_dir(dir.path());
        let model = spec(b"0123456789abcdef");
        place(&model, &models, "rev1", b"0123456789abcdef");
        let running = rimu.model_download.lock().unwrap();
        assert!(!rimu.model_ready_with(&model));
        drop(running);
        assert!(rimu.model_ready_with(&model));
    }

    /// The download replaces an older commit's cache with the pinned one,
    /// and verifies complete files of the pinned commit without a request.
    #[test]
    fn the_download_fetches_the_pinned_commit_only_when_needed() {
        let (dir, rimu) = open();
        let models = models_dir(dir.path());
        let model = spec(b"0123456789abcdef");
        place(&model, &models, "old", b"0123456789abcdef");
        let fetch = OneFile { body: b"0123456789abcdef", status: None, stop: None };
        assert_eq!(rimu.download_model_with(&model, &fetch, &Seen::default()).unwrap(), SearchModelDownload::Ready);
        assert!(model.is_verified(&models));
        assert_eq!(std::fs::read_to_string(model.ref_path(&models)).unwrap(), "rev1");

        let other = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(other.path().to_string_lossy().into_owned(), true).unwrap();
        let models = models_dir(other.path());
        place(&model, &models, "rev1", b"0123456789abcdef");
        let refusing = OneFile { body: b"", status: Some(500), stop: None };
        assert_eq!(rimu.download_model_with(&model, &refusing, &Seen::default()).unwrap(), SearchModelDownload::Ready);
        assert!(model.is_verified(&models));
    }

    /// A failing server is a network error; nothing is switched on.
    #[test]
    fn a_failed_download_is_a_network_error() {
        let (_dir, rimu) = open();
        let fetch = OneFile { body: b"0123456789abcdef", status: Some(503), stop: None };
        let result = rimu.download_model_with(&spec(b"0123456789abcdef"), &fetch, &Seen::default());
        assert!(matches!(result, Err(RimuError::Network { .. })), "{result:?}");
        assert!(!rimu.search_by_meaning());
    }

    /// Stopping ends the download as `Stopped` and keeps the part.
    #[test]
    fn stopping_is_not_an_error() {
        let (dir, rimu) = open();
        let model = spec(b"0123456789abcdef");
        let fetch = OneFile { body: b"0123456789abcdef", status: None, stop: Some(rimu.clone()) };
        let seen = Seen::default();
        assert_eq!(rimu.download_model_with(&model, &fetch, &seen).unwrap(), SearchModelDownload::Stopped);
        let part = model.part_path(&models_dir(dir.path()), &model.files[0]);
        assert_eq!(std::fs::metadata(part).unwrap().len(), 3);
        assert!(!model.is_ready(&models_dir(dir.path())));
    }
}
