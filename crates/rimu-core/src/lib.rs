//! Rimu's core facade.
//!
//! [`Core`] owns the local store and the search index and keeps them in step:
//! mail comes in through [`Core::ingest`], is indexed by
//! [`Core::index_pending`], and is found again through [`Core::search`]. The
//! UI and the sync engine talk to this crate, never to the parts directly.

mod actions;
mod compose;
mod error;
mod filters;
pub mod legacy;
mod outbox;
mod quoted;
mod read;
mod reply;
mod rules;
mod system_search;
mod trackers;

use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Mutex;
use std::time::Instant;

use rimu_embed::{Embedder, VectorStore};
use rimu_extract::{extract_text, Limits};
use rimu_model::DocId;
use rimu_search::{
    embed_step, parse_query_at, Fragment, HighlightScope, HighlightTerms, Highlighter, SearchIndex, SearchOptions,
};
pub use rimu_search::{DayClock, EmbedStep, SortOrder};
use rimu_store::{AddressSuggestion, Arrival, Ingested, Location, MessageSummary, Store};

pub use actions::DEFAULT_UNDO_WINDOW;
pub use compose::Draft;
pub use error::{CoreError, Result};
pub use outbox::OutgoingView;
pub use quoted::QuotedDocument;
pub use read::{DarkModeBody, MessageDetails, RemoteState, RenderedMessage};
pub use rimu_mime::OutgoingAttachment;
pub use rimu_mime::{AttachmentData, InlinePart};
pub use rules::{ActionActivity, RuleActivity, RuleSkip, RulesReport};
pub use system_search::SystemSearchDoc;

/// Directory of the store inside the data directory.
const STORE_DIR: &str = "store";
/// Directory of the keyword index inside the data directory.
const INDEX_DIR: &str = "index";
/// Directory of the vector store inside the data directory.
const VECTORS_DIR: &str = "vectors";
/// Messages per step of [`Core::embed_pending`].
const EMBED_PENDING_STEP: usize = 32;

/// One search result, ready for a list row.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchRow {
    /// The message's list summary, read from the store at query time.
    pub summary: MessageSummary,
    /// Relevance score; higher is better.
    pub score: f32,
    /// Highlighted excerpt as text fragments; nothing is highlighted in a
    /// result found by meaning alone.
    pub snippet: Vec<Fragment>,
    /// True when only the semantic retriever found the message, not any keyword
    /// (typo-corrected words count as keywords).
    pub meaning_only: bool,
}

/// One page of search results.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchPage {
    /// Number of matching messages (an estimate once semantic hits are mixed in).
    pub total: usize,
    /// The requested window of results, best first.
    pub rows: Vec<SearchRow>,
    /// Typed words that matched nothing and the indexed word searched
    /// instead, in query order.
    pub corrections: Vec<rimu_search::Correction>,
    /// The words to show highlighted while these results are browsed.
    pub highlight: SearchHighlight,
}

/// The words a search matched, per place they are shown highlighted in.
///
/// Each list holds the index terms the keyword query searched for there: the
/// typed words with their stems, completions and typo corrections; a quoted
/// phrase is one entry, its words joined by spaces. A plain word is in every
/// list, an operator's word only where it looked (`from:anna` is in `sender`
/// alone). Pass a list to [`mark_text`] or [`Core::render_message_marked`].
/// Results found by meaning alone are not highlighted.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SearchHighlight {
    /// Words highlighted in subjects.
    pub subject: Vec<String>,
    /// Words highlighted in sender names and addresses.
    pub sender: Vec<String>,
    /// Words highlighted in message bodies and body previews.
    pub body: Vec<String>,
    /// Words highlighted in attachment file names.
    pub attachment_names: Vec<String>,
}

impl From<&HighlightTerms> for SearchHighlight {
    /// Read the per-place lists out of a search's terms.
    fn from(terms: &HighlightTerms) -> Self {
        Self {
            subject: terms.terms(HighlightScope::Subject),
            sender: terms.terms(HighlightScope::Sender),
            body: terms.terms(HighlightScope::Body),
            attachment_names: terms.terms(HighlightScope::AttachmentName),
        }
    }
}

/// Cut `text` into matched and unmatched pieces for display.
///
/// Inputs: the text as shown and one of the [`SearchHighlight`] lists. The
/// text is cut into words as the index cuts them and a word is matched
/// whole, whatever its case or accents. Returns the pieces in order, the
/// text unchanged when joined; an empty list when nothing matches.
pub fn mark_text(text: &str, terms: &[String]) -> Vec<Fragment> {
    if terms.is_empty() {
        return Vec::new();
    }
    Highlighter::from_term_list(terms).mark(text)
}

/// The core: local store plus search index.
pub struct Core {
    /// Metadata and raw messages.
    store: Store,
    /// Keyword index.
    index: SearchIndex,
    /// Embedding model and vectors, when semantic search is switched on.
    semantic: Option<SemanticIndex>,
    /// Known trackers, removed from rendered mail.
    trackers: std::sync::Arc<rimu_render::SharedTrackerList>,
}

/// The semantic half of search.
struct SemanticIndex {
    /// The embedding model.
    embedder: Box<dyn Embedder>,
    /// Vectors by message id; locked for the short time a search or a batch
    /// of new vectors needs it.
    vectors: Mutex<VectorStore>,
    /// Searches running or waiting right now; background embedding stops
    /// between messages while this is not zero.
    searches: AtomicUsize,
    /// Whether semantic search is in use. While false nothing is embedded
    /// and searches match by words only; the vectors are kept.
    active: AtomicBool,
}

/// Counts a search in [`SemanticIndex::searches`] for as long as it lives.
struct SearchInFlight<'a>(&'a AtomicUsize);

impl<'a> SearchInFlight<'a> {
    /// Count one more search. Input: the counter. Returns the guard.
    fn begin(counter: &'a AtomicUsize) -> Self {
        counter.fetch_add(1, Ordering::SeqCst);
        Self(counter)
    }
}

impl Drop for SearchInFlight<'_> {
    /// The search is over: count it out.
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

impl Core {
    /// Open the core's data directory, creating it as needed.
    ///
    /// Input: the data directory: the one Rimu owns (`…/Rimu`, or the one
    /// given with `--data`), never a parent of it. It and its `store`
    /// directory are created for their owner only and, on Unix, made so
    /// when found open to other users ([`make_private`]). If the keyword
    /// index is new or was rebuilt for a schema change, every message is
    /// queued for indexing again. The tracker list in use is the stored
    /// download when it is newer than the bundled one. Returns the core or
    /// the first error from the store or the index.
    pub fn open(dir: &Path) -> Result<Self> {
        rimu_store::create_private_dir(dir)?;
        make_private(dir);
        let store = Store::open(&dir.join(STORE_DIR))?;
        make_private(&dir.join(STORE_DIR));
        let index = SearchIndex::open(&dir.join(INDEX_DIR)).map_err(CoreError::Search)?;
        if index.is_fresh() {
            store.reset_indexed()?;
        }
        let trackers = trackers::load_tracker_list(&store)?;
        let core = Self { store, index, semantic: None, trackers };
        core.build_address_book_if_missing()?;
        Ok(core)
    }

    /// Build the address book from stored mail when it is empty.
    ///
    /// Mail stored before the address book existed is parsed once; afterwards
    /// ingest keeps it up to date. Returns an error if the store fails.
    fn build_address_book_if_missing(&self) -> Result<()> {
        if self.store.has_addresses()? {
            return Ok(());
        }
        for id in self.store.all_message_ids()? {
            let raw = self.store.raw_message(id)?;
            if let Some(parsed) = rimu_mime::parse_message(&raw, &rimu_mime::no_extract) {
                self.store.record_message_addresses(self.store.message_account(id)?, &parsed)?;
            }
        }
        Ok(())
    }

    /// Suggest recipients for what the user has typed in an address field.
    ///
    /// Inputs: the typed text and the maximum number of suggestions. People
    /// written to often and recently come first. Returns the suggestions.
    pub fn suggest_recipients(&self, typed: &str, limit: usize) -> Result<Vec<AddressSuggestion>> {
        Ok(self.store.suggest_addresses(typed, limit, actions::unix_now())?)
    }

    /// Open the core with semantic search switched on.
    ///
    /// Inputs: the data directory and the embedding model. Vectors made by a
    /// different model are discarded by the vector store and rebuilt by
    /// [`Core::embed_pending`]. Returns the core or the first error.
    pub fn open_with_embedder(dir: &Path, embedder: Box<dyn Embedder>) -> Result<Self> {
        let mut core = Self::open(dir)?;
        let vectors = VectorStore::open(&dir.join(VECTORS_DIR), embedder.model_id(), embedder.dim())
            .map_err(CoreError::Search)?;
        core.semantic = Some(SemanticIndex {
            embedder,
            vectors: Mutex::new(vectors),
            searches: AtomicUsize::new(0),
            active: AtomicBool::new(true),
        });
        Ok(core)
    }

    /// Switch semantic search off or on while the core is open.
    ///
    /// Input: whether to use it. Off, [`Core::embed_step`] does nothing and
    /// searches match by words only, so the embedding model is never
    /// loaded; vectors already made are kept and used again when it is
    /// switched back on. Returns whether semantic search is on afterwards:
    /// always false for a core opened without an embedder.
    pub fn set_semantic_active(&self, active: bool) -> bool {
        match &self.semantic {
            Some(semantic) => {
                semantic.active.store(active, Ordering::SeqCst);
                active
            }
            None => false,
        }
    }

    /// Whether semantic search is in use.
    ///
    /// Returns true when the core has an embedder and it is switched on.
    pub fn semantic_active(&self) -> bool {
        self.active_semantic().is_some()
    }

    /// The semantic index, when it is switched on.
    ///
    /// Returns `None` for a core without an embedder or with it switched off.
    fn active_semantic(&self) -> Option<&SemanticIndex> {
        self.semantic.as_ref().filter(|semantic| semantic.active.load(Ordering::SeqCst))
    }

    /// Embed indexed messages that have no vectors yet, newest first.
    ///
    /// Inputs: an optional deadline after which the pass stops between
    /// batches, so it can run in short slices beside sync. Only messages
    /// already in the keyword index are considered. Returns the number of
    /// messages embedded; zero when semantic search is off or nothing is left.
    pub fn embed_pending(&self, deadline: Option<Instant>) -> Result<u64> {
        let mut total = 0;
        loop {
            let step = self.embed_step(EMBED_PENDING_STEP)?;
            total += step.embedded;
            if step.remaining == 0 || deadline.is_some_and(|d| Instant::now() >= d) {
                return Ok(total);
            }
            if step.embedded == 0 {
                // A search is running; let it finish before the next step.
                std::thread::yield_now();
            }
        }
    }

    /// Embed a few of the newest indexed messages that have no vectors yet.
    ///
    /// Input: the most messages to embed in this call. Made to be called
    /// again and again from a low-priority background loop: the vectors are
    /// saved before it returns, so the work continues where it stopped after
    /// a restart, and a search that starts meanwhile goes first (the step
    /// stops after the message it is on). Returns what was embedded and what
    /// is left; all zeros when semantic search is off.
    pub fn embed_step(&self, max_messages: usize) -> Result<EmbedStep> {
        let Some(semantic) = self.active_semantic() else { return Ok(EmbedStep::default()) };
        let search_waiting = || semantic.searches.load(Ordering::SeqCst) > 0;
        embed_step(&self.index, semantic.embedder.as_ref(), &semantic.vectors, max_messages, &search_waiting)
            .map_err(CoreError::Search)
    }

    /// The local store, for account, mailbox and list queries.
    pub fn store(&self) -> &Store {
        &self.store
    }

    /// Record one downloaded message.
    ///
    /// Inputs: where the copy sits on the server and its raw bytes. The
    /// message is parsed and stored; indexing happens later in
    /// [`Core::index_pending`]. Returns the message id, its thread and
    /// whether it is new, or [`CoreError::NotAMessage`] for unparseable bytes.
    /// Rules never run on a message recorded this way; sync uses
    /// [`Core::ingest_as`].
    pub fn ingest(&self, location: &Location, raw: &[u8]) -> Result<Ingested> {
        self.ingest_as(location, raw, Arrival::Existing)
    }

    /// Record one downloaded message, saying how sync came across it.
    ///
    /// Inputs: as [`Core::ingest`], plus whether the copy is new mail
    /// ([`Arrival::New`]) or was already on the server when its mailbox was
    /// first synced. New mail in the Inbox is marked, together with being
    /// stored, as waiting for [`Core::run_pending_rules`]. Returns as
    /// [`Core::ingest`].
    pub fn ingest_as(&self, location: &Location, raw: &[u8], arrival: Arrival) -> Result<Ingested> {
        // Attachment text is only needed for the index, so skip extraction here.
        let parsed = rimu_mime::parse_message(raw, &rimu_mime::no_extract).ok_or(CoreError::NotAMessage)?;
        Ok(self.store.ingest_as(location, raw, &parsed, arrival)?)
    }

    /// Index up to `batch` messages that are waiting for the keyword index.
    ///
    /// Each message is re-read from its raw file, parsed with attachment text
    /// extraction and added to the index. The index is committed before the
    /// messages are marked, so a crash in between only repeats work. Returns
    /// the number of messages indexed; zero means the queue is empty.
    pub fn index_pending(&self, batch: usize) -> Result<usize> {
        let ids = self.store.unindexed(batch)?;
        if ids.is_empty() {
            return Ok(0);
        }
        let limits = Limits::default();
        let extract = |data: &[u8], mime: &str, name: Option<&str>| extract_text(data, mime, name, &limits);
        for id in &ids {
            let raw = self.store.raw_message(*id)?;
            let account = self.store.account(self.store.message_account(*id)?)?;
            // A message that parsed at ingest parses again; skip it if the file changed underneath us.
            if let Some(parsed) = rimu_mime::parse_message(&raw, &extract) {
                self.index.add(&parsed.to_index_doc(*id, &account.email)).map_err(CoreError::Search)?;
            }
        }
        self.index.commit().map_err(CoreError::Search)?;
        self.store.mark_indexed(&ids)?;
        Ok(ids.len())
    }

    /// Remove an account and all mail that belongs only to it.
    ///
    /// Input: the account. Deletes its rows, then the messages no mailbox
    /// holds any more, their raw files and their search index entries. Mail
    /// on the server is untouched. Returns how many messages were deleted
    /// locally, or an error if the account does not exist.
    pub fn remove_account(&self, account: rimu_store::AccountId) -> Result<usize> {
        let ids = self.store.remove_account(account)?;
        self.forget_indexed(&ids)?;
        Ok(ids.len())
    }

    /// Delete messages that no longer exist on the server.
    ///
    /// Call at the end of a sync pass. Removes messages without copies from
    /// the store and the index. Returns the ids removed.
    pub fn purge_deleted(&self) -> Result<Vec<DocId>> {
        let ids = self.store.purge_orphans()?;
        self.forget_indexed(&ids)?;
        Ok(ids)
    }

    /// Remove deleted messages from the keyword and semantic indexes.
    ///
    /// Input: the ids of messages the store no longer has. Does nothing for
    /// an empty list.
    fn forget_indexed(&self, ids: &[DocId]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        for id in ids {
            self.index.delete(*id).map_err(CoreError::Search)?;
        }
        if let Some(semantic) = &self.semantic {
            let mut vectors = semantic.vectors.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            for id in ids {
                vectors.remove(*id).map_err(CoreError::Search)?;
            }
            vectors.flush().map_err(CoreError::Search)?;
        }
        self.index.commit().map_err(CoreError::Search)?;
        Ok(())
    }

    /// Search mail.
    ///
    /// Inputs: the query in Rimu's query language, the number of rows to
    /// return and the number to skip. Folder and flag filters are resolved by
    /// the store; Trash and Junk are hidden unless the query names a mailbox
    /// or says `in:all`. With semantic search on, messages that match by
    /// meaning are fused into the ranking. Returns one page of results, best
    /// first.
    pub fn search(&self, query: &str, limit: usize, offset: usize) -> Result<SearchPage> {
        self.search_sorted(query, SortOrder::Relevance, DayClock::utc_now(), limit, offset)
    }

    /// Search with a chosen order and the user's day for relative dates.
    ///
    /// Inputs: as [`Core::search`], plus the order (relevance, newest first
    /// or oldest first; a date order returns one flat list that includes the
    /// matches by meaning) and the clock that decides what `after:today`,
    /// `before:yesterday` and `after:7d` mean. Returns one page of results.
    pub fn search_sorted(
        &self,
        query: &str,
        sort: SortOrder,
        clock: DayClock,
        limit: usize,
        offset: usize,
    ) -> Result<SearchPage> {
        let parsed = parse_query_at(query, clock);
        let allow = filters::allow_list(&self.store, &parsed.state_filters)?;
        // Announce the search first, so background embedding gets out of the way.
        let active = self.active_semantic();
        let _in_flight = active.map(|s| SearchInFlight::begin(&s.searches));
        let vectors = active.map(|s| (s, s.vectors.lock().unwrap_or_else(|poisoned| poisoned.into_inner())));
        let semantic = vectors.as_ref().map(|(s, guard)| (s.embedder.as_ref(), &**guard));
        let options = SearchOptions { sort, limit, offset, ..SearchOptions::default() };
        let results = self.index.search_with(&parsed, allow.as_ref(), semantic, &options).map_err(CoreError::Search)?;
        drop(vectors);

        let ids: Vec<DocId> = results.hits.iter().map(|hit| hit.doc_id).collect();
        let mut summaries = self.store.summaries(&ids)?.into_iter().peekable();
        let mut rows = Vec::with_capacity(results.hits.len());
        for hit in results.hits {
            let meaning_only = hit.is_meaning_only();
            // `summaries` keeps the hit order and skips ids deleted since indexing.
            if let Some(summary) = summaries.next_if(|s| s.doc_id == hit.doc_id) {
                let snippet = if meaning_only { without_highlight(hit.snippet) } else { hit.snippet };
                rows.push(SearchRow { summary, score: hit.score, meaning_only, snippet });
            }
        }
        let highlight = SearchHighlight::from(&results.highlight);
        Ok(SearchPage { total: results.total, rows, corrections: results.corrections, highlight })
    }
}

/// The same excerpt with nothing highlighted (a result found by meaning
/// alone did not match the words, so a stray word in it is not marked).
///
/// Returns the excerpt as one plain piece, or empty when it was empty.
fn without_highlight(snippet: Vec<Fragment>) -> Vec<Fragment> {
    let text: String = snippet.into_iter().map(|f| f.text).collect();
    if text.is_empty() {
        Vec::new()
    } else {
        vec![Fragment { text, hl: false }]
    }
}

/// Make a directory of Rimu's own private to its owner, if it is not.
///
/// Input: the data directory or its `store` directory. A failure (a file
/// system without Unix modes, a directory owned by another user) does not
/// stop the core from opening: the mail stays usable, and the failure is
/// logged. Returns nothing.
fn make_private(dir: &Path) {
    match rimu_store::restrict_to_owner(dir) {
        Ok(true) => tracing::info!(dir = %dir.display(), "data directory made private to its owner"),
        Ok(false) => {}
        Err(e) => tracing::warn!(dir = %dir.display(), error = %e, "could not make the data directory private"),
    }
}

#[cfg(all(test, unix))]
mod tests {
    use std::os::unix::fs::PermissionsExt;

    use super::*;

    /// The permission bits of a directory.
    fn mode(dir: &Path) -> u32 {
        std::fs::metadata(dir).unwrap().permissions().mode() & 0o777
    }

    #[test]
    fn a_new_data_directory_is_private() {
        let parent = tempfile::tempdir().unwrap();
        let dir = parent.path().join("Rimu");
        Core::open(&dir).unwrap();
        assert_eq!((mode(&dir), mode(&dir.join(STORE_DIR))), (0o700, 0o700));
    }

    #[test]
    fn an_open_data_directory_is_made_private_and_its_parent_left_alone() {
        let parent = tempfile::tempdir().unwrap();
        let dir = parent.path().join("Rimu");
        Core::open(&dir).unwrap();
        for open in [&dir, &dir.join(STORE_DIR), &parent.path().to_path_buf()] {
            std::fs::set_permissions(open, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        Core::open(&dir).unwrap();
        assert_eq!((mode(&dir), mode(&dir.join(STORE_DIR))), (0o700, 0o700));
        assert_eq!(mode(parent.path()), 0o755);
    }
}
