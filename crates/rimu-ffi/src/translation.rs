//! Translation across the bridge: what language a message is in, the model
//! downloads, and a message rendered in another language.
//!
//! Mail is translated on this machine by the Bergamot engine
//! (`rimu-bergamot`), with models from the pinned catalog in
//! `rimu-translate`. Nothing of a message leaves the machine: the only
//! requests are the model downloads the user starts with
//! [`Rimu::download_translation_models`], which send nothing but the file
//! addresses. Translated fragments are kept in memory only, so showing a
//! message again, or with its remote images, does not translate it twice.
//! See "Translation" in `docs/architecture.md`.

use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use rimu_net::{DownloadSink, UreqDownload};
use rimu_translate::download::{self, DownloadError, DownloadProgress, Fetch, FetchSink};
use rimu_translate::{detect_language, Catalog, CatalogModel, Markup, TextTranslator, TranslateError, Translator};

use crate::types::{MessageLayout, RenderedBody};
use crate::{Result, Rimu, RimuError};

/// Folder of translation models inside a data directory.
const TRANSLATION_DIR: &str = "translation";
/// Translated fragments kept in memory; one more empties the cache.
const MAX_CACHED_FRAGMENTS: usize = 8192;
/// The most translation threads.
const MAX_WORKERS: usize = 4;

/// Told how far a translation model download is. Called on the downloading
/// thread.
#[uniffi::export(callback_interface)]
pub trait TranslationDownloadListener: Send + Sync {
    /// Bytes fetched so far and the size of the whole download.
    fn on_progress(&self, done_bytes: u64, total_bytes: u64);
}

/// How a translation model download ended without an error.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TranslationDownload {
    /// Every model the pair needs is on disk and checked.
    Ready,
    /// [`Rimu::stop_translation_download`] stopped it; what was downloaded
    /// is kept and the next download continues from there.
    Stopped,
}

/// What translating between two languages still needs.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TranslationNeed {
    /// The models that are not downloaded yet, by key (`ru-en`); empty when
    /// the pair can be translated now.
    pub missing: Vec<String>,
    /// Bytes downloading them fetches.
    pub download_bytes: u64,
}

/// A downloaded translation model.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InstalledTranslationModel {
    /// Source language code.
    pub from: String,
    /// Target language code.
    pub to: String,
    /// Bytes it takes on disk.
    pub bytes: u64,
}

/// A message rendered in another language.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TranslatedBody {
    /// The document, as [`Rimu::render_message`] returns it, with the
    /// body's text translated.
    pub body: RenderedBody,
    /// The translated subject.
    pub subject: String,
}

/// A cached translation's key: source, target, whether HTML, and the text.
type CacheKey = (String, String, bool, String);

/// The translation state of one open core.
pub(crate) struct TranslationState {
    /// The pinned models.
    pub(crate) catalog: Catalog,
    /// Where models are installed.
    dir: PathBuf,
    /// The translator, made on first use; an injected one in tests.
    translator: Mutex<Option<Arc<dyn TextTranslator>>>,
    /// Translations made in this run.
    cache: Mutex<HashMap<CacheKey, String>>,
    /// Held while models download, so only one download runs.
    downloading: Mutex<()>,
    /// Set to stop the running download.
    stop: AtomicBool,
}

impl TranslationState {
    /// The state for a data directory.
    ///
    /// Input: the data directory. Nothing is created or loaded yet.
    pub(crate) fn new(data_dir: &Path) -> Self {
        Self {
            catalog: Catalog::bundled(),
            dir: data_dir.join(TRANSLATION_DIR),
            translator: Mutex::new(None),
            cache: Mutex::new(HashMap::new()),
            downloading: Mutex::new(()),
            stop: AtomicBool::new(false),
        }
    }

    /// The translator, started on first use.
    fn translator(&self) -> Result<Arc<dyn TextTranslator>> {
        let mut slot = self.translator.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(translator) = slot.as_ref() {
            return Ok(translator.clone());
        }
        let workers = std::thread::available_parallelism().map_or(1, usize::from).div_ceil(2).min(MAX_WORKERS);
        let translator: Arc<dyn TextTranslator> =
            Arc::new(Translator::new(self.catalog.clone(), self.dir.clone(), workers).map_err(translate_error)?);
        *slot = Some(translator.clone());
        Ok(translator)
    }

    /// Translates texts, taking those translated before from the cache.
    ///
    /// Inputs: two language codes, the texts and whether they are HTML
    /// fragments. Returns one translation for each text, in order.
    pub(crate) fn translate(&self, from: &str, to: &str, texts: &[&str], markup: Markup) -> Result<Vec<String>> {
        let html = match markup {
            Markup::Html => true,
            Markup::Plain => false,
        };
        let key = |text: &str| (from.to_string(), to.to_string(), html, text.to_string());
        let mut results: Vec<Option<String>> = {
            let cache = self.cache.lock().unwrap_or_else(PoisonError::into_inner);
            texts.iter().map(|text| cache.get(&key(text)).cloned()).collect()
        };
        let missing: Vec<usize> = (0..texts.len()).filter(|index| results[*index].is_none()).collect();
        if !missing.is_empty() {
            let wanted: Vec<&str> = missing.iter().map(|index| texts[*index]).collect();
            let translated = self.translator()?.translate(from, to, &wanted, markup).map_err(translate_error)?;
            if translated.len() != wanted.len() {
                return Err(RimuError::Storage { message: "The translation came back incomplete.".to_string() });
            }
            let mut cache = self.cache.lock().unwrap_or_else(PoisonError::into_inner);
            if cache.len() + translated.len() > MAX_CACHED_FRAGMENTS {
                cache.clear();
            }
            for (index, text) in missing.into_iter().zip(translated) {
                cache.insert(key(texts[index]), text.clone());
                results[index] = Some(text);
            }
        }
        Ok(results.into_iter().map(Option::unwrap_or_default).collect())
    }

    /// The models a pair needs, or `Invalid` when it cannot be translated.
    fn route(&self, from: &str, to: &str) -> Result<Vec<&CatalogModel>> {
        Translator::route(&self.catalog, from, to).map_err(translate_error)
    }
}

/// Group a translation error for the app.
///
/// Input: the error. Returns `Invalid` for a pair that cannot be translated
/// or a build without the engine, `NotFound` for a model that is not
/// downloaded, and `Storage` for an engine failure.
fn translate_error(error: TranslateError) -> RimuError {
    let message = error.to_string();
    match error {
        TranslateError::NoRoute { .. } => RimuError::Invalid { message },
        TranslateError::NotInstalled(_) => RimuError::NotFound { message },
        TranslateError::Engine(engine) => match engine {
            rimu_translate::EngineError::NotBuilt | rimu_translate::EngineError::ZeroByte => {
                RimuError::Invalid { message }
            }
            rimu_translate::EngineError::Start(_)
            | rimu_translate::EngineError::Model(_)
            | rimu_translate::EngineError::Translate(_) => RimuError::Storage { message },
        },
    }
}

/// Group a download error for the app.
///
/// Input: the error (never `Cancelled`, which is not an error across the
/// bridge). Returns `Storage` for a disk failure and `Network` otherwise.
fn download_error(error: DownloadError) -> RimuError {
    let message = error.to_string();
    match error {
        DownloadError::Storage(_) => RimuError::Storage { message },
        DownloadError::Cancelled
        | DownloadError::Network(_)
        | DownloadError::Status { .. }
        | DownloadError::Corrupt { .. } => RimuError::Network { message },
    }
}

/// How many redirects a model download follows before it gives up.
const MAX_REDIRECTS: usize = 3;

/// [`Fetch`] over the real HTTPS client.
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

impl Fetch for NetFetch {
    /// A checked HTTPS GET streamed into the sink, following up to
    /// [`MAX_REDIRECTS`] redirects (a release file on GitHub answers with
    /// one to its storage host). Every hop is a request of its own, so each
    /// address gets the same destination checks; what arrives is still only
    /// kept when its size and hashes are the catalog's.
    fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> std::result::Result<u16, String> {
        let mut url = url.to_string();
        for _ in 0..=MAX_REDIRECTS {
            let reply = self.client.get(&url, offset, &mut SinkAdapter { inner: sink }).map_err(|e| e.to_string())?;
            match (reply.status, reply.location) {
                (301 | 302 | 303 | 307 | 308, Some(next)) => url = next,
                (status, _) => return Ok(status),
            }
        }
        Err("too many redirects".to_string())
    }
}

impl Rimu {
    /// Download the models of a pair with a given fetcher; the body of
    /// [`Rimu::download_translation_models`], separate so tests can use a
    /// fake server.
    ///
    /// Inputs: two language codes, the fetcher and the listener. Returns
    /// how it ended; `Invalid` when a download is already running or the
    /// pair cannot be translated.
    pub(crate) fn download_translation_with(
        &self,
        from: &str,
        to: &str,
        fetch: &dyn Fetch,
        listener: &dyn TranslationDownloadListener,
    ) -> Result<TranslationDownload> {
        let state = &self.translation;
        let Ok(_running) = state.downloading.try_lock() else {
            return Err(RimuError::Invalid { message: "Translation models are already downloading.".to_string() });
        };
        state.stop.store(false, Ordering::SeqCst);
        let missing: Vec<&CatalogModel> =
            state.route(from, to)?.into_iter().filter(|model| !download::is_installed(&state.dir, model)).collect();
        let total: u64 = missing.iter().map(|model| model.download_size()).sum();
        let mut before = 0u64;
        for model in missing {
            let mut report =
                |progress: DownloadProgress| listener.on_progress((before + progress.done).min(total), total);
            match download::download(&state.catalog, model, &state.dir, fetch, &state.stop, &mut report) {
                Ok(()) => before += model.download_size(),
                Err(DownloadError::Cancelled) => return Ok(TranslationDownload::Stopped),
                Err(error) => {
                    tracing::warn!(%error, model = %model.key(), "translation model download failed");
                    return Err(download_error(error));
                }
            }
        }
        listener.on_progress(total, total);
        Ok(TranslationDownload::Ready)
    }

    /// Use a given translator instead of the engine, for tests.
    #[cfg(test)]
    pub(crate) fn set_translator(&self, translator: Arc<dyn TextTranslator>) {
        *self.translation.translator.lock().unwrap() = Some(translator);
    }
}

#[uniffi::export]
impl Rimu {
    /// Whether this build can translate.
    ///
    /// Returns false for a core built without the translation engine; the
    /// app then offers no translation.
    pub fn translation_built(&self) -> bool {
        rimu_translate::engine_built()
    }

    /// The languages mail can be translated into, as codes (`en`, `de`,
    /// `zh_hant`), sorted.
    pub fn translation_targets(&self) -> Vec<String> {
        self.translation.catalog.targets().into_iter().map(str::to_string).collect()
    }

    /// The languages mail can be translated from into a language, sorted.
    ///
    /// Input: the target language code. Returns the source codes; empty
    /// for a target the catalog does not have.
    pub fn translation_sources(&self, to: String) -> Vec<String> {
        self.translation.catalog.sources_for(&to).into_iter().map(str::to_string).collect()
    }

    /// The language a message is written in.
    ///
    /// Input: the message. The subject and the start of the body are
    /// looked at, on this machine. Returns the language code, or `None`
    /// when there is too little text to be sure or the language is not one
    /// that can be translated.
    pub fn message_language(&self, message_id: u64) -> Result<Option<String>> {
        let text = self.core.message_text(message_id)?;
        let sample = format!("{}\n{}", text.subject, text.body);
        Ok(detect_language(&sample).map(str::to_string))
    }

    /// What translating between two languages still needs.
    ///
    /// Inputs: two language codes. Returns the models to download and
    /// their size (nothing and zero when the pair is ready), or `Invalid`
    /// when the pair cannot be translated.
    pub fn translation_need(&self, from: String, to: String) -> Result<TranslationNeed> {
        let state = &self.translation;
        let missing: Vec<&CatalogModel> =
            state.route(&from, &to)?.into_iter().filter(|model| !download::is_installed(&state.dir, model)).collect();
        Ok(TranslationNeed {
            missing: missing.iter().map(|model| model.key()).collect(),
            download_bytes: missing.iter().map(|model| model.download_size()).sum(),
        })
    }

    /// Download the models that translate one language into another.
    ///
    /// Blocks until the download ends, so call it from a background thread.
    /// Files come over HTTPS from the catalog's pinned addresses, continue
    /// from where an earlier download stopped, and are checked against
    /// their known sizes and SHA-256 hashes before use. Nothing about the
    /// user or their mail is sent. Inputs: two language codes and a
    /// listener told the progress (about every 256 KB). Returns `Ready`
    /// when every model of the pair is on disk (at once when they already
    /// were) or `Stopped` after [`Rimu::stop_translation_download`]; a
    /// `Network` error when the download failed after its retries,
    /// `Storage` when the disk did, and `Invalid` when a download is
    /// already running or the pair cannot be translated.
    pub fn download_translation_models(
        &self,
        from: String,
        to: String,
        listener: Box<dyn TranslationDownloadListener>,
    ) -> Result<TranslationDownload> {
        let fetch = NetFetch { client: UreqDownload::new() };
        self.download_translation_with(&from, &to, &fetch, listener.as_ref())
    }

    /// Ask a running translation model download to stop.
    ///
    /// The download returns `Stopped` within one chunk; partial files stay
    /// for the next download. Does nothing when none is running.
    pub fn stop_translation_download(&self) {
        self.translation.stop.store(true, Ordering::SeqCst);
    }

    /// The downloaded translation models, in catalog order.
    pub fn translation_models(&self) -> Vec<InstalledTranslationModel> {
        let state = &self.translation;
        download::installed(&state.dir, &state.catalog)
            .into_iter()
            .map(|model| InstalledTranslationModel {
                from: model.from.clone(),
                to: model.to.clone(),
                bytes: model.disk_size(),
            })
            .collect()
    }

    /// Remove a downloaded translation model.
    ///
    /// Inputs: the model's two language codes, as
    /// [`Rimu::translation_models`] lists them. Returns `NotFound` for a
    /// model the catalog does not have and `Storage` when the files could
    /// not be removed; removing a model that is not downloaded is fine.
    pub fn remove_translation_model(&self, from: String, to: String) -> Result<()> {
        let state = &self.translation;
        let key = format!("{from}-{to}");
        let model = state
            .catalog
            .models
            .get(&key)
            .ok_or_else(|| RimuError::NotFound { message: format!("There is no {key} translation model.") })?;
        download::remove(&state.dir, model).map_err(|error| RimuError::Storage { message: error.to_string() })
    }

    /// [`Rimu::render_message_highlighted`] with the message translated.
    ///
    /// Inputs: as [`Rimu::render_message_highlighted`], plus the language
    /// the message is in, the language to show it in and the layout (see
    /// [`Rimu::render_message_laid_out`]; a simplified mail is translated
    /// after it was simplified). The body's text
    /// and the subject are translated on this machine; markup, links,
    /// images, blocked remote content, folded quotes and marked matches are
    /// as in the untranslated document. Blocks while translating (a second
    /// or so for a long mail, more the first time a model is loaded), so
    /// call it from a background thread. Returns the document and the
    /// translated subject; `NotFound` when a model the pair needs is not
    /// downloaded, `Invalid` when the pair cannot be translated or this
    /// build has no engine, `Storage` when the engine failed.
    pub fn render_message_translated(
        &self,
        message_id: u64,
        allow_remote: bool,
        terms: Vec<String>,
        from: String,
        to: String,
        layout: MessageLayout,
    ) -> Result<TranslatedBody> {
        let state = &self.translation;
        let failure: RefCell<Option<RimuError>> = RefCell::new(None);
        let translate = |fragments: &[&str]| -> Vec<String> {
            if failure.borrow().is_some() {
                return Vec::new();
            }
            match state.translate(&from, &to, fragments, Markup::Html) {
                Ok(translated) => translated,
                Err(error) => {
                    *failure.borrow_mut() = Some(error);
                    Vec::new()
                }
            }
        };
        let rendered =
            self.core.render_message_translated(message_id, allow_remote, &terms, layout.into(), &translate)?;
        if let Some(error) = failure.into_inner() {
            return Err(error);
        }
        let subject = self.core.message_text(message_id)?.subject;
        let subject = if subject.trim().is_empty() {
            subject
        } else {
            state.translate(&from, &to, &[subject.as_str()], Markup::Plain)?.pop().unwrap_or(subject)
        };
        Ok(TranslatedBody { body: rendered.into(), subject })
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::io::Write;
    use std::sync::atomic::AtomicUsize;

    use rimu_store::{Flags, Location, MailboxRole};
    use rimu_translate::{CatalogFile, FileRole};
    use sha2::{Digest, Sha256};

    use super::*;

    /// Opens a core in a new directory with one Russian HTML message.
    ///
    /// Returns the directory guard, the core and the message's id.
    fn with_russian_mail() -> (tempfile::TempDir, Arc<Rimu>, u64) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = "Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Фотографии с дачи\r\n\
Content-Type: text/html; charset=utf-8\r\n\r\n<p>Привет! Скинула <b>фотографии</b> с дачи, посмотри, когда будет минутка.</p>\
<p>Яблок в этом году столько, что ветки пришлось подпирать.</p>\r\n";
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let doc = rimu.core.ingest(&location, raw.as_bytes()).unwrap().doc_id;
        (dir, rimu, doc)
    }

    /// Translates by swapping a few words; counts the fragments it is given.
    #[derive(Default)]
    struct Swap {
        /// Fragments translated so far.
        fragments: AtomicUsize,
        /// Answer every call with this error instead.
        fail: bool,
    }

    impl TextTranslator for Swap {
        fn translate(
            &self,
            from: &str,
            to: &str,
            texts: &[&str],
            _markup: Markup,
        ) -> std::result::Result<Vec<String>, TranslateError> {
            assert_eq!((from, to), ("ru", "en"));
            if self.fail {
                return Err(TranslateError::NotInstalled("ru-en".to_string()));
            }
            self.fragments.fetch_add(texts.len(), Ordering::SeqCst);
            Ok(texts
                .iter()
                .map(|t| t.replace("Привет", "Hello").replace("фотографии", "photos").replace("Фотографии", "Photos"))
                .collect())
        }
    }

    #[test]
    fn a_message_is_detected_translated_and_not_translated_twice() {
        let (_dir, rimu, doc) = with_russian_mail();
        assert_eq!(rimu.message_language(doc).unwrap().as_deref(), Some("ru"));
        let swap = Arc::new(Swap::default());
        rimu.set_translator(swap.clone());

        let first = rimu
            .render_message_translated(doc, false, Vec::new(), "ru".into(), "en".into(), MessageLayout::AsSent)
            .unwrap();
        assert!(first.body.document.contains("Hello! Скинула <b>photos</b>"), "{}", first.body.document);
        assert_eq!(first.subject, "Photos с дачи");
        let made = swap.fragments.load(Ordering::SeqCst);
        assert_eq!(made, 3, "two paragraphs and the subject");

        let again = rimu
            .render_message_translated(doc, true, Vec::new(), "ru".into(), "en".into(), MessageLayout::AsSent)
            .unwrap();
        assert_eq!(again.subject, first.subject);
        assert_eq!(swap.fragments.load(Ordering::SeqCst), made, "the second render came from memory");

        let original = rimu.render_message(doc, false).unwrap();
        assert!(original.document.contains("Привет! Скинула <b>фотографии</b>"));
    }

    #[test]
    fn a_message_file_is_detected_and_translated() {
        let (_dir, rimu, stored) = with_russian_mail();
        let raw = rimu.raw_message(stored).unwrap();
        let file = rimu.open_message_file(raw).unwrap().id;
        assert_eq!(rimu.message_language(file).unwrap().as_deref(), Some("ru"));
        rimu.set_translator(Arc::new(Swap::default()));
        let translated = rimu
            .render_message_translated(file, false, Vec::new(), "ru".into(), "en".into(), MessageLayout::AsSent)
            .unwrap();
        assert!(translated.body.document.contains("Hello!"), "{}", translated.body.document);
        assert_eq!(translated.subject, "Photos с дачи");
    }

    #[test]
    fn a_traditional_chinese_message_needs_the_traditional_model() {
        let (_dir, rimu, _doc) = with_russian_mail();
        // The plain-text alternative says nothing about the mail's language.
        let raw = "Message-ID: <2@x>\r\nSubject: Notice\r\n\
Content-Type: multipart/alternative; boundary=B\r\n\r\n\
--B\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nYour program does not show HTML messages.\r\n\
--B\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<p>親愛的客戶：閣下的服務計劃期限即將屆滿，我們會自動續約。</p>\r\n--B--\r\n";
        let message = rimu.open_message_file(raw.as_bytes().to_vec()).unwrap().id;

        let language = rimu.message_language(message).unwrap().unwrap();
        assert_eq!(language, "zh_hant");
        assert_eq!(rimu.translation_need(language, "en".into()).unwrap().missing, ["zh_hant-en"]);
    }

    #[test]
    fn a_translation_that_fails_is_an_error_not_an_untranslated_body() {
        let (_dir, rimu, doc) = with_russian_mail();
        rimu.set_translator(Arc::new(Swap { fail: true, ..Swap::default() }));
        let result =
            rimu.render_message_translated(doc, false, Vec::new(), "ru".into(), "en".into(), MessageLayout::AsSent);
        assert!(matches!(result, Err(RimuError::NotFound { .. })), "{result:?}");
    }

    #[test]
    fn the_catalog_answers_what_can_be_translated_and_what_it_needs() {
        let (_dir, rimu, _doc) = with_russian_mail();
        assert!(rimu.translation_targets().contains(&"en".to_string()));
        assert!(rimu.translation_sources("en".into()).contains(&"ru".to_string()));
        assert!(rimu.translation_sources("xx".into()).is_empty());
        let need = rimu.translation_need("ru".into(), "de".into()).unwrap();
        assert_eq!(need.missing, vec!["ru-en".to_string(), "en-de".to_string()]);
        assert!(need.download_bytes > 20_000_000);
        assert!(matches!(rimu.translation_need("xx".into(), "en".into()), Err(RimuError::Invalid { .. })));
        assert!(rimu.translation_models().is_empty());
        assert!(matches!(rimu.remove_translation_model("xx".into(), "en".into()), Err(RimuError::NotFound { .. })));
        #[cfg(not(feature = "engine"))]
        {
            assert!(!rimu.translation_built());
            let result = rimu.render_message_translated(
                _doc,
                false,
                Vec::new(),
                "ru".into(),
                "en".into(),
                MessageLayout::AsSent,
            );
            assert!(matches!(result, Err(RimuError::Invalid { .. })), "{result:?}");
        }
    }

    /// Lowercase hex SHA-256 of bytes.
    fn sha(bytes: &[u8]) -> String {
        Sha256::digest(bytes).iter().map(|byte| format!("{byte:02x}")).collect()
    }

    /// A catalog with one small `ru-en` model, and its gzip bodies by URL.
    fn small_catalog() -> (Catalog, HashMap<String, Vec<u8>>) {
        let mut files = BTreeMap::new();
        let mut bodies = HashMap::new();
        for (role, name, content) in [
            (FileRole::Model, "model.bin", &b"a small model, long enough for several chunks"[..]),
            (FileRole::LexicalShortlist, "lex.bin", &b"shortlist"[..]),
            (FileRole::Vocab, "vocab.spm", &b"vocabulary"[..]),
        ] {
            let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
            encoder.write_all(content).unwrap();
            let packed = encoder.finish().unwrap();
            let path = format!("models/ru-en/{name}.gz");
            let file = CatalogFile {
                path: path.clone(),
                gz_size: packed.len() as u64,
                gz_sha256: sha(&packed),
                size: content.len() as u64,
                sha256: sha(content),
            };
            bodies.insert(format!("https://h.example/{path}"), packed);
            files.insert(role, file);
        }
        let model = CatalogModel { from: "ru".into(), to: "en".into(), architecture: "tiny".into(), files };
        let models = BTreeMap::from([("ru-en".to_string(), model)]);
        (Catalog { base_url: "https://h.example".into(), mirror_url: None, models }, bodies)
    }

    /// Serves the bodies; can stop the download after the first chunk.
    struct Server {
        /// Gzip bodies by URL.
        bodies: HashMap<String, Vec<u8>>,
        /// The core to stop after the first chunk, if set.
        stop: Option<Arc<Rimu>>,
    }

    impl Fetch for Server {
        fn fetch(&self, url: &str, offset: u64, sink: &mut dyn FetchSink) -> std::result::Result<u16, String> {
            let Some(body) = self.bodies.get(url) else {
                return Ok(404);
            };
            sink.begin(offset > 0).map_err(|e| e.to_string())?;
            for chunk in body[offset as usize..].chunks(7) {
                sink.write(chunk).map_err(|e| e.to_string())?;
                if let Some(rimu) = &self.stop {
                    rimu.stop_translation_download();
                }
            }
            Ok(if offset > 0 { 206 } else { 200 })
        }
    }

    /// Records the progress it is told.
    #[derive(Default)]
    struct Seen(Mutex<Vec<(u64, u64)>>);

    impl TranslationDownloadListener for Seen {
        fn on_progress(&self, done_bytes: u64, total_bytes: u64) {
            self.0.lock().unwrap().push((done_bytes, total_bytes));
        }
    }

    /// Opens a core whose catalog is [`small_catalog`].
    fn with_small_catalog() -> (tempfile::TempDir, Arc<Rimu>, HashMap<String, Vec<u8>>) {
        let dir = tempfile::tempdir().unwrap();
        let mut rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let (catalog, bodies) = small_catalog();
        Arc::get_mut(&mut rimu).expect("no other owner yet").translation.catalog = catalog;
        (dir, rimu, bodies)
    }

    #[test]
    fn models_download_are_listed_and_can_be_removed() {
        let (_dir, rimu, bodies) = with_small_catalog();
        let need = rimu.translation_need("ru".into(), "en".into()).unwrap();
        assert_eq!(need.missing, vec!["ru-en".to_string()]);
        let seen = Seen::default();
        let server = Server { bodies, stop: None };
        assert_eq!(rimu.download_translation_with("ru", "en", &server, &seen).unwrap(), TranslationDownload::Ready);
        let progress = seen.0.lock().unwrap().clone();
        assert_eq!(progress.last(), Some(&(need.download_bytes, need.download_bytes)));
        assert!(progress.windows(2).all(|pair| pair[0].0 <= pair[1].0));
        assert_eq!(
            rimu.translation_models(),
            vec![InstalledTranslationModel { from: "ru".into(), to: "en".into(), bytes: 45 + 9 + 10 }]
        );
        let ready = rimu.translation_need("ru".into(), "en".into()).unwrap();
        assert_eq!(ready, TranslationNeed { missing: Vec::new(), download_bytes: 0 });
        rimu.remove_translation_model("ru".into(), "en".into()).unwrap();
        assert!(rimu.translation_models().is_empty());
    }

    #[test]
    fn a_download_can_be_stopped_and_a_failed_one_is_a_network_error() {
        let (_dir, rimu, bodies) = with_small_catalog();
        let stopping = Server { bodies: bodies.clone(), stop: Some(rimu.clone()) };
        let seen = Seen::default();
        assert_eq!(rimu.download_translation_with("ru", "en", &stopping, &seen).unwrap(), TranslationDownload::Stopped);
        assert!(rimu.translation_models().is_empty());
        let empty = Server { bodies: HashMap::new(), stop: None };
        let failed = rimu.download_translation_with("ru", "en", &empty, &seen);
        assert!(matches!(failed, Err(RimuError::Network { .. })), "{failed:?}");
        let server = Server { bodies, stop: None };
        assert_eq!(rimu.download_translation_with("ru", "en", &server, &seen).unwrap(), TranslationDownload::Ready);
    }

    /// The whole path on the real engine and the real catalog: download the
    /// Russian to English model from its pinned address, then translate a
    /// message. Runs only with the `engine` feature and
    /// `RIMU_TRANSLATE_LIVE=1`, since it fetches about 25 MB.
    #[cfg(feature = "engine")]
    #[test]
    fn live_download_and_translation() {
        if std::env::var_os("RIMU_TRANSLATE_LIVE").is_none() {
            return;
        }
        let (_dir, rimu, doc) = with_russian_mail();
        assert!(rimu.translation_built());
        let seen = Box::new(Seen::default());
        let ended = rimu.download_translation_models("ru".into(), "en".into(), seen).unwrap();
        assert_eq!(ended, TranslationDownload::Ready);
        assert_eq!(rimu.translation_models().len(), 1);
        let translated = rimu
            .render_message_translated(doc, false, Vec::new(), "ru".into(), "en".into(), MessageLayout::AsSent)
            .unwrap();
        let document = translated.body.document.to_lowercase();
        assert!(document.contains("<b>") && document.contains("photo"), "{}", translated.body.document);
        assert!(document.contains("apples"), "{}", translated.body.document);
        assert!(translated.subject.to_lowercase().contains("photo"), "{}", translated.subject);
    }
}
