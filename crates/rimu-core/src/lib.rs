//! Rimu's core facade.
//!
//! [`Core`] owns the local store and the search index and keeps them in step:
//! mail comes in through [`Core::ingest`], is indexed by
//! [`Core::index_pending`], and is found again through [`Core::search`]. The
//! UI and the sync engine talk to this crate, never to the parts directly.

mod actions;
mod attachment_mention;
mod backup;
mod batches;
mod blocked_senders;
mod compose;
mod draft_versions;
mod encrypted_mail;
mod encrypted_original;
mod error;
mod file_messages;
mod filters;
mod garbled_text_repair;
mod invite;
mod invite_versions;
mod mailbox_admin;
mod outbox;
mod outgoing_signing;
mod quoted;
mod read;
mod recipient_name;
mod removed_account;
mod reply;
mod rules;
mod scans;
mod sender_trust;
mod sending_stop;
mod signed_mail;
mod signer_keys;
mod snooze;
mod stale_index;
mod stored_html_preview_repair;
mod stored_sender_repair;
mod system_search;
mod trackers;
mod unmarked_encrypted_mail;
mod unsubscribe;

use std::collections::HashSet;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use rimu_embed::{Embedder, VectorStore};
use rimu_extract::{extract_attachment, pdf_parser_busy, Extraction, Limits};
use rimu_model::{DocId, IndexDoc};
use rimu_search::{
    embed_step, parse_query_at, EmbedLimits, Fragment, HighlightScope, HighlightTerms, Highlighter, ParsedQuery,
    SearchIndex, SearchOptions, Semantic,
};
pub use rimu_search::{DayClock, EmbedStep, SortOrder};
use rimu_store::{
    AddressSuggestion, Arrival, Contact, IndexKind, Ingested, Location, MessageFile, MessageSummary, StaleEntry, Store,
};

pub use actions::DEFAULT_UNDO_WINDOW;
pub use attachment_mention::{attachment_mention, own_markdown};
pub use backup::{recover, ImportReport};
pub use compose::{Draft, ExpectedSender};
pub use encrypted_mail::{
    generate_pgp_key, import_pgp_key, pgp_key_names_mailbox, CredentialLookup, EncryptionKind, EncryptionStatus,
    OwnPgpKey, OwnSmimeCertificate, SharedSmimeIdentity,
};
pub use encrypted_original::{AnswerKind, EncryptedOriginal};
pub use error::{CoreError, Result};
pub use file_messages::{file_thread_id, FileMessage, FILE_MESSAGE_BASE};
pub use filters::AssumedFlags;
pub use garbled_text_repair::GarbledTextStep;
pub use invite::{InviteAnswer, InviteCard, InviteReply, InviteState, InviteTime, StoredInviteAnswer};
pub use mailbox_admin::{CreatePlan, DeletePlan, FolderRefusal, MailboxNameProblem, MoveParent, RenamePlan};
pub use outbox::OutgoingView;
pub use outgoing_signing::{SignedForSending, SigningFailure, COULD_NOT_SIGN};
pub use quoted::{QuotedDocument, QuotedKind};
pub use read::{DarkModeBody, MessageDetails, MessageText, RemoteState, RenderedMessage, SenderTrust};
pub use recipient_name::{recipient_name, RecipientName};
pub use removed_account::{RemovedAccount, UndeliveredMessage};
pub use rimu_crypto::{KeyWrap, PgpImportError, SmimeIdentity};
/// Whether a file to recognize text in is a picture or a PDF.
pub use rimu_extract::ScanKind;
pub use rimu_mime::HeaderField;
pub use rimu_mime::OutgoingAttachment;
pub use rimu_mime::{AttachmentData, InlinePart};
/// How much of the sender's design a rendered message keeps.
pub use rimu_render::Layout;
pub use rimu_store::OutgoingSigning;
/// What the list says in place of the first words of an encrypted message
/// it holds nothing of.
pub use rimu_store::ENCRYPTED_PREVIEW;
pub use rimu_store::{
    backup_summary, AccountToSignIn, AutomaticBackup, BackupError, BackupFile, BackupKind, BackupSummary, Counts,
    LostFile, LostFiles, LostParts, OmissionReason, OmittedFile, OmittedFiles, RecoveryReport, RestoreReport,
    StoreProblem,
};
pub use rules::{ActionActivity, RuleActivity, RuleSkip, RulesReport};
pub use scans::{RecognizeStep, RecognizedText, ScannedFile, TextRecognizer};
pub use sending_stop::SendingStop;
pub use signed_mail::{PgpKeyOrigin, SenderKeyImport, SigningStatus, SigningUnchecked};
pub use system_search::SystemSearchDoc;
pub use unmarked_encrypted_mail::EncryptionLook;
pub use unsubscribe::{UnsubscribeMethod, UnsubscribeOffer, DEFAULT_UNSUBSCRIBE_SUBJECT};

/// Directory of the store inside the data directory.
const STORE_DIR: &str = "store";
/// Directory of the keyword index inside the data directory.
const INDEX_DIR: &str = "index";
/// Directory of the vector store inside the data directory.
const VECTORS_DIR: &str = "vectors";
/// Messages per step of [`Core::embed_pending`].
const EMBED_PENDING_STEP: usize = 32;

/// Attachment text extractor used for indexing: `(bytes, mime, file name)`
/// to what came of it, telling a busy PDF parser apart from "no text".
type AttachmentExtractor<'a> = &'a (dyn Fn(&[u8], &str, Option<&str>) -> Extraction + Sync);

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
/// phrase is one entry, its words joined by spaces, and `inv*` stands for
/// every word starting with "inv". A plain word is in every list, an
/// operator's word only where it looked (`from:anna` is in `sender` alone).
/// Pass a list to [`mark_text`] or [`Core::render_message_marked`].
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
    /// Messages left waiting for the keyword index because the PDF parser
    /// was busy; skipped until it is free. Kept in memory only: after a
    /// restart they are simply waiting again.
    deferred_index: Mutex<HashSet<DocId>>,
    /// Messages opened from files, held in memory only.
    files: file_messages::FileMessages,
    /// The keys encrypted mail is opened with, the "Search encrypted
    /// mail" choice and the messages opened lately; in memory only.
    encryption: encrypted_mail::EncryptionState,
    /// Held while a batch is added to the keyword index and while the
    /// rows of encrypted messages are replaced, so that no message is
    /// indexed in a form that is being replaced.
    index_gate: Mutex<()>,
    /// Whether there are vectors on disk that this core, which has no
    /// embedder, cannot open.
    has_unopened_vectors: bool,
    /// Held while stored mail is looked through to tell what may be shown of
    /// it, so that whoever waits for that waits for the pass under way.
    looking: Mutex<()>,
    /// Held for the whole of a [`Core::recognize_step`], so that one file at
    /// a time is recognized. Nothing else waits for it.
    recognizing: Mutex<()>,
    /// Encrypted messages whose scans are passed over for now; in memory
    /// only.
    closed_scans: Mutex<scans::ClosedMessages>,
    /// The accounts that hand no further message to their server.
    sending_stops: sending_stop::SendingStops,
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
    /// Counts the removals of messages that changed or were deleted. A
    /// vector made from what was read before one is not written after it;
    /// it changes under the lock of `vectors`.
    changes: AtomicU64,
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
    /// when found open to other users (`make_private`). If the keyword
    /// index is empty (new, or rebuilt because its schema changed or its
    /// files were damaged), every message is queued for indexing again. The tracker list in use is the stored
    /// download when it is newer than the bundled one. Once per store,
    /// rows of signed mail that name a sender from inside the signature
    /// are put right (see `stored_sender_repair`), and so are list previews
    /// that show HTML tags (see `stored_html_preview_repair`); the versions
    /// of stored invitations are noted (see `invite_versions`). The newest
    /// messages whose text is withheld until they were looked at are looked at
    /// now (see `unmarked_encrypted_mail`). Before the
    /// database is updated to a new schema, what exists only in it is backed
    /// up into `backups`. Returns the core or the first error from the store
    /// or the index; [`CoreError::problem`] tells a damaged database, for
    /// which there is [`recover`], from other trouble.
    pub fn open(dir: &Path) -> Result<Self> {
        rimu_store::create_private_dir(dir)?;
        make_private(dir);
        let store = Store::open_with_backups(&dir.join(STORE_DIR), &dir.join(backup::BACKUPS_DIR))?;
        make_private(&dir.join(STORE_DIR));
        let index = SearchIndex::open(&dir.join(INDEX_DIR)).map_err(CoreError::Search)?;
        if index.is_fresh() {
            store.reset_indexed()?;
        }
        let trackers = trackers::load_tracker_list(&store)?;
        let encryption = encrypted_mail::EncryptionState::new(encrypted_mail::stored_search_setting(&store)?);
        let core = Self {
            store,
            index,
            semantic: None,
            trackers,
            deferred_index: Mutex::new(HashSet::new()),
            files: file_messages::FileMessages::default(),
            encryption,
            index_gate: Mutex::new(()),
            has_unopened_vectors: stale_index::has_vectors(&dir.join(VECTORS_DIR)),
            looking: Mutex::new(()),
            recognizing: Mutex::new(()),
            closed_scans: Mutex::new(scans::ClosedMessages::default()),
            sending_stops: sending_stop::SendingStops::default(),
        };
        core.build_address_book_if_missing()?;
        core.repair_stored_senders()?;
        core.repair_html_previews()?;
        core.note_stored_invites()?;
        core.look_at_newest_withheld()?;
        Ok(core)
    }

    /// Build the address book from stored mail when it is empty.
    ///
    /// Mail stored before the address book existed is parsed once; afterwards
    /// ingest keeps it up to date. A message whose file is missing or
    /// damaged is left out. Returns an error if the store fails.
    fn build_address_book_if_missing(&self) -> Result<()> {
        if self.store.has_addresses()? {
            return Ok(());
        }
        for id in self.store.all_message_ids()? {
            let raw = match self.store.message_file(id)? {
                MessageFile::Read(raw) => raw,
                MessageFile::Purged | MessageFile::Unreadable => continue,
            };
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

    /// What the mail in the store says about an address: its name, how many
    /// messages came from it and went to it, and when the last one was.
    ///
    /// Input: the address. Returns `None` for one no mail came from or went to.
    pub fn contact(&self, email: &str) -> Result<Option<Contact>> {
        Ok(self.store.contact(email)?)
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
            changes: AtomicU64::new(0),
        });
        core.has_unopened_vectors = false;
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
    /// stops after the message it is on). A message whose text changed since
    /// its vector was made counts as without one, once the keyword index has
    /// the new text. Returns what was embedded and what
    /// is left; all zeros when semantic search is off.
    pub fn embed_step(&self, max_messages: usize) -> Result<EmbedStep> {
        let Some(semantic) = self.active_semantic() else { return Ok(EmbedStep::default()) };
        let search_waiting = || semantic.searches.load(Ordering::SeqCst) > 0;
        // In this order: what changes after the count is not written, and
        // what changes after the notes were read stays noted.
        let changes = semantic.changes.load(Ordering::SeqCst);
        let entries = self.store.stale_entries()?;
        let stale = entries.iter().filter(|entry| entry.keywords).map(|entry| entry.doc).collect();
        semantic
            .vectors
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .set_stale(entries.iter().filter(|entry| entry.vectors).map(|entry| entry.doc));
        let limits = EmbedLimits { stale: &stale, is_current: &|| semantic.changes.load(Ordering::SeqCst) == changes };
        let (step, written) = embed_step(
            &self.index,
            semantic.embedder.as_ref(),
            &semantic.vectors,
            max_messages,
            &search_waiting,
            &limits,
        )
        .map_err(CoreError::Search)?;
        let written: HashSet<DocId> = written.into_iter().collect();
        let replaced: Vec<StaleEntry> =
            entries.into_iter().filter(|entry| entry.vectors && written.contains(&entry.doc)).collect();
        self.store.stale_removed(IndexKind::Vectors, &replaced)?;
        Ok(step)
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
    /// stored, as waiting for [`Core::run_pending_rules`]. An S/MIME
    /// opaque-signed message is parsed in its unwrapped form, so its row has
    /// the text's preview; the stored bytes are the ones given. Whether it is
    /// encrypted, and whether the row says something from inside, is stored
    /// with it, or found out now for one that was stored before and could not
    /// be read since. A verified
    /// sender's `Autocrypt` key is kept for checking their signatures; a
    /// failure there is logged and never loses the message. Returns as
    /// [`Core::ingest`].
    pub fn ingest_as(&self, location: &Location, raw: &[u8], arrival: Arrival) -> Result<Ingested> {
        // Attachment text is only needed for the index, so skip extraction
        // here. The list row describes the text to read: for mail wrapped
        // in its S/MIME signature the text inside, and for encrypted mail
        // what the search choice lets the store keep (see `encrypted_mail`).
        // The bytes are stored as sent.
        let changes = self.encryption.listing_changes();
        let (parsed, source) = self.listed_from(raw, &rimu_mime::no_extract).ok_or(CoreError::NotAMessage)?;
        let ingested = self.store.ingest_known(location, raw, &parsed, source, arrival)?;
        if source.is_encrypted() {
            self.relist_if_changed(ingested.doc_id, changes)?;
        }
        if !ingested.is_new {
            self.look_again(ingested.doc_id)?;
        }
        // A key the sender's mail program announces is kept for checking
        // their signatures. Never a reason to lose the message.
        if let Err(error) = self.learn_sender_key(ingested.doc_id, raw) {
            tracing::warn!(%error, "could not read the sender's key");
        }
        // Likewise which version of a meeting it is about.
        let account = self.store.message_account(ingested.doc_id)?;
        if let Err(error) = self.note_invite_version(account, raw, &parsed) {
            tracing::warn!(%error, "could not note an invitation's version");
        }
        Ok(ingested)
    }

    /// Index up to `batch` messages that are waiting for the keyword index.
    ///
    /// Each message is re-read from its raw file, parsed with attachment text
    /// extraction and added to the index. The index is committed before the
    /// messages are marked, so a crash in between only repeats work. A
    /// message with a PDF that found the parser busy (an earlier PDF overran
    /// its time and is still being parsed) is added without that text but
    /// left waiting, and skipped by later calls until the parser is free;
    /// then it is indexed again with the text. A message purged while it is
    /// being indexed (its account removed, or deleted on the server) does
    /// not come back: before the commit the batch is checked against the
    /// store and what is gone is removed again (see
    /// `Core::index_pending_with`); one already gone when its turn comes
    /// is skipped. So is one whose file is missing or damaged: it is logged,
    /// left out of the queue, and indexed once sync has downloaded it again
    /// (see [`Store::message_file`]). Text recognized in a message's scans
    /// earlier is indexed with it; attachments that may be scans and were
    /// not read yet are queued for [`Core::recognize_step`], which this
    /// never waits for. What the indexes hold of messages that changed or
    /// were deleted, and could not be removed earlier, is removed first
    /// (see `stale_index`). Returns the number of messages taken in by this call,
    /// deferred and skipped ones included; zero means nothing is left that
    /// can be indexed now.
    pub fn index_pending(&self, batch: usize) -> Result<usize> {
        let limits = Limits::default();
        let extract = |data: &[u8], mime: &str, name: Option<&str>| extract_attachment(data, mime, name, &limits);
        self.index_pending_with(batch, &extract, &pdf_parser_busy)
    }

    /// The body of [`Core::index_pending`], with the attachment extractor
    /// and the parser's busy check passed in so tests can stand in for the
    /// PDF parser.
    ///
    /// Inputs: the most messages to take in, the extractor `(bytes, mime,
    /// file name)`, and whether the PDF parser is busy. A message is put
    /// aside when an attachment came back [`Extraction::Busy`] and none
    /// [`Extraction::TimedOut`] (a message whose own PDF overran is final,
    /// so a hostile file is not parsed again).
    ///
    /// Why a purged message cannot come back: the purge deletes the row,
    /// then queues the index deletion and commits (`remove_deleted_entries`).
    /// Index writes are ordered by the one writer behind its mutex, and a
    /// deletion removes only documents added before it. This call adds the
    /// batch, then looks up which rows still exist, and queues a deletion
    /// (and commits) for those that do not before its own commit. A purge
    /// whose row deletion came before that look-up is caught by it; one
    /// that came after queues its own deletion after these additions. The
    /// same holds when the batch stops on an error: what was added is
    /// checked before the error is returned. Returns as
    /// [`Core::index_pending`].
    fn index_pending_with(
        &self,
        batch: usize,
        extract: AttachmentExtractor<'_>,
        parser_busy: &dyn Fn() -> bool,
    ) -> Result<usize> {
        let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Err(error) = self.note_old_leftovers().and_then(|()| self.remove_stale_entries()) {
            // They stay noted, and must not stop new mail from being indexed.
            tracing::warn!(%error, "could not remove what the search indexes hold of changed messages");
        }
        let skip: HashSet<DocId> = {
            let mut deferred = self.deferred_index.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
            if !deferred.is_empty() && !parser_busy() {
                deferred.clear();
            }
            deferred.clone()
        };
        let ids: Vec<DocId> =
            self.store.unindexed(batch + skip.len())?.into_iter().filter(|id| !skip.contains(id)).take(batch).collect();
        if ids.is_empty() {
            return Ok(0);
        }
        let mut done = Vec::with_capacity(ids.len());
        let mut deferred = Vec::new();
        let mut added = Vec::with_capacity(ids.len());
        let mut may_be_scans = Vec::new();
        let mut add_all = || -> Result<()> {
            for id in &ids {
                let busy = AtomicBool::new(false);
                let timed_out = AtomicBool::new(false);
                let pdf_answers = scans::PdfAnswers::default();
                let text_of = |data: &[u8], mime: &str, name: Option<&str>| {
                    let extraction = extract(data, mime, name);
                    pdf_answers.note(data, mime, name, &extraction);
                    match extraction {
                        Extraction::Text(text) => Some(text),
                        Extraction::NoText | Extraction::Locked => None,
                        Extraction::TimedOut => {
                            timed_out.store(true, Ordering::SeqCst);
                            None
                        }
                        Extraction::Busy => {
                            busy.store(true, Ordering::SeqCst);
                            None
                        }
                    }
                };
                let Some((raw, email)) = self.indexable(*id)? else {
                    // Purged since the queue was read, or its file is bad:
                    // nothing to index, and it is not marked as indexed.
                    continue;
                };
                // A message that parsed at ingest parses again; skip it if the file changed underneath us.
                if let Some(mut parsed) = self.listed(&raw, &text_of) {
                    may_be_scans.push((*id, scans::scans_in(&parsed, pdf_answers)));
                    scans::add_recognized(&mut parsed, self.store.recognized_texts(*id)?);
                    added.push(*id);
                    let doc = IndexDoc { size: raw.len() as u64, ..parsed.to_index_doc(*id, &email) };
                    self.index.add(&doc).map_err(CoreError::Search)?;
                }
                if busy.load(Ordering::SeqCst) && !timed_out.load(Ordering::SeqCst) {
                    deferred.push(*id);
                } else {
                    done.push(*id);
                }
            }
            Ok(())
        };
        let outcome = add_all();
        let gone = self.vanished(&added)?;
        self.delete_words(&gone)?;
        outcome?;
        self.index.commit().map_err(CoreError::Search)?;
        // Before the mark: cut short in between, the message is indexed again.
        self.store.queue_scans(&may_be_scans)?;
        // A row deleted meanwhile is simply not marked.
        self.store.mark_indexed(&done)?;
        if !deferred.is_empty() {
            self.deferred_index.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).extend(deferred);
        }
        Ok(ids.len())
    }

    /// A waiting message's raw bytes and its account's address, for the
    /// index.
    ///
    /// Input: the message id. Returns `None` when the message was purged
    /// (its row, or its file after the row, is gone) or its file is missing
    /// or damaged, or the first other error.
    fn indexable(&self, id: DocId) -> Result<Option<(Vec<u8>, String)>> {
        // What of it is indexed is decided by `Core::listed`.
        let raw = match self.store.message_file(id)? {
            MessageFile::Read(raw) => raw,
            MessageFile::Purged | MessageFile::Unreadable => return Ok(None),
        };
        let email = || -> Result<String> { Ok(self.store.account(self.store.message_account(id)?)?.email) };
        match email() {
            Ok(email) => Ok(Some((raw, email))),
            Err(error) if self.vanished(&[id])?.is_empty() => Err(error),
            Err(_) => Ok(None),
        }
    }

    /// The messages among `ids` that the store no longer has.
    ///
    /// Input: message ids. Returns those without a row, in the given
    /// order, or the first store error.
    fn vanished(&self, ids: &[DocId]) -> Result<Vec<DocId>> {
        let mut gone = Vec::new();
        for &id in ids {
            match self.store.message_account(id) {
                Ok(_) => {}
                Err(rimu_store::StoreError::NotFound(_)) => gone.push(id),
                Err(error) => return Err(error.into()),
            }
        }
        Ok(gone)
    }

    /// Remove an account and all mail that belongs only to it.
    ///
    /// Input: the account. Deletes its rows, then the messages no mailbox
    /// holds any more, their raw files and their search index entries, and
    /// forgets its OpenPGP key (which then signs nothing, also not for
    /// another account that has the address as an alias). Its drafts go too;
    /// mail that waited to go out and surely was not sent becomes drafts
    /// without an account ([`rimu_store::Store::left_drafts`]), and
    /// [`Core::remove_account_with_outgoing`] says what else there was. Mail
    /// on the server is untouched. Once the store has deleted the account it
    /// is gone, whatever becomes of the search entries: when they cannot be
    /// deleted that is logged, and [`Core::index_pending`] tries again (see
    /// `stale_index`). Returns how many messages were deleted
    /// locally, or an error, with nothing deleted, if the account does not
    /// exist or the store fails.
    pub fn remove_account(&self, account: rimu_store::AccountId) -> Result<usize> {
        Ok(self.remove_account_with_outgoing(account)?.messages)
    }

    /// Delete an account's messages that no longer exist on the server.
    ///
    /// Input: the account. Call at the end of its sync pass. Removes its
    /// messages without copies from the store and the index; other accounts
    /// may be in the middle of their own pass and are left alone. Returns the
    /// ids removed.
    pub fn purge_deleted(&self, account: rimu_store::AccountId) -> Result<Vec<DocId>> {
        let ids = self.store.purge_orphans(account)?;
        if !ids.is_empty() {
            self.remove_deleted_entries()?;
        }
        Ok(ids)
    }

    /// [`Core::purge_deleted`] after a sync pass that could not read every
    /// mailbox: messages that wait for something stay
    /// ([`rimu_store::Store::purge_orphans_so_far`]).
    ///
    /// Input: the account. Returns the ids removed.
    pub fn purge_deleted_so_far(&self, account: rimu_store::AccountId) -> Result<Vec<DocId>> {
        let ids = self.store.purge_orphans_so_far(account)?;
        if !ids.is_empty() {
            self.remove_deleted_entries()?;
        }
        Ok(ids)
    }

    /// Search mail.
    ///
    /// Inputs: the query in Rimu's query language, the number of rows to
    /// return and the number to skip. Folder, label and flag filters are
    /// resolved by the store; Trash and Junk are hidden unless the query
    /// names a mailbox or says `in:all` (in alternatives, only that one shows
    /// them). With semantic search on, messages that match by
    /// meaning are fused into the ranking. A message whose text changed is
    /// not found by the old one: until an index has the new text, it does
    /// not find the message at all. Returns one page of results, best
    /// first.
    pub fn search(&self, query: &str, limit: usize, offset: usize) -> Result<SearchPage> {
        self.search_sorted(query, SortOrder::Relevance, DayClock::utc_now(), limit, offset)
    }

    /// Search with a chosen order and the user's day for relative dates.
    ///
    /// Inputs: as [`Core::search`], plus the order (relevance, newest first
    /// or oldest first; a date order lists the matches by meaning only when
    /// nothing matches by word) and the clock that decides what `after:today`,
    /// `before:yesterday` and `after:7d` mean. Returns one page of results.
    pub fn search_sorted(
        &self,
        query: &str,
        sort: SortOrder,
        clock: DayClock,
        limit: usize,
        offset: usize,
    ) -> Result<SearchPage> {
        let results = self.in_scope(query, clock, &[], |parsed, scope, semantic, stale| {
            let options = SearchOptions { sort, limit, offset, stale, ..SearchOptions::default() };
            self.index.search_grouped(parsed, scope.allow.as_ref(), &scope.groups, semantic, &options)
        })?;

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

    /// Which of some messages a search finds now, without reading its
    /// results: those that are on one of the pages of
    /// [`Core::search_sorted`].
    ///
    /// Inputs: the query, the order and the clock as for [`Core::search_sorted`], the
    /// messages asked about, and flags some of them are taken to have
    /// instead of their own: whether a message would be found if it were
    /// still unread. A message that does not exist is not found.
    /// Returns the summaries of those found, with their real flags, in the
    /// order asked.
    pub fn search_among(
        &self,
        query: &str,
        sort: SortOrder,
        clock: DayClock,
        ids: &[DocId],
        assumed: &[AssumedFlags],
    ) -> Result<Vec<MessageSummary>> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let found = self.in_scope(query, clock, assumed, |parsed, scope, semantic, stale| {
            let options = SearchOptions { sort, stale, ..SearchOptions::default() };
            self.index.search_among(parsed, scope.allow.as_ref(), &scope.groups, semantic, &options, ids)
        })?;
        let ids: Vec<DocId> = ids.iter().copied().filter(|id| found.contains(id)).collect();
        // Leaves out what was deleted since it was indexed.
        Ok(self.store.summaries(&ids)?)
    }

    /// Ask the index something about a query, with what the store lets
    /// through of it.
    ///
    /// Inputs: the query, the clock for its relative dates, the flags some
    /// messages are taken to have instead of their own, and what to ask:
    /// it is given the parsed query, the sets of its state filters, the
    /// embedder with its vectors when semantic search is on, and the
    /// messages the keyword index holds an old text of. Returns its answer.
    fn in_scope<T>(
        &self,
        query: &str,
        clock: DayClock,
        assumed: &[AssumedFlags],
        ask: impl FnOnce(&ParsedQuery, &filters::Scope, Option<Semantic<'_>>, Arc<HashSet<DocId>>) -> anyhow::Result<T>,
    ) -> Result<T> {
        let parsed = parse_query_at(query, clock);
        let scope = filters::resolve(&self.store, &parsed, assumed)?;
        // Announce the search first, so background embedding gets out of the way.
        let active = self.active_semantic();
        let _in_flight = active.map(|s| SearchInFlight::begin(&s.searches));
        let mut vectors = active.map(|s| (s, s.vectors.lock().unwrap_or_else(|poisoned| poisoned.into_inner())));
        if let Some((_, vectors)) = &mut vectors {
            vectors.set_stale(self.store.stale_messages(IndexKind::Vectors)?);
        }
        let stale = Arc::new(self.store.stale_messages(IndexKind::Keywords)?.into_iter().collect());
        let semantic = vectors.as_ref().map(|(s, guard)| (s.embedder.as_ref(), &**guard));
        ask(&parsed, &scope, semantic, stale).map_err(CoreError::Search)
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

#[cfg(test)]
mod index_tests {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

    use rimu_extract::Extraction;
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// A message with `pdfs` PDF attachments, `report<n>.pdf`.
    fn with_pdfs(id: &str, subject: &str, pdfs: usize) -> Vec<u8> {
        let mut raw = format!(
            "Message-ID: <{id}>\r\nFrom: a@example.com\r\nSubject: {subject}\r\n\
             Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n\
             --b\r\nContent-Type: text/plain\r\n\r\nsee attached\r\n"
        );
        for n in 0..pdfs {
            raw.push_str(&format!(
                "--b\r\nContent-Type: application/pdf; name=\"report{n}.pdf\"\r\n\
                 Content-Disposition: attachment; filename=\"report{n}.pdf\"\r\n\r\n%PDF-1.4\r\n"
            ));
        }
        raw.push_str("--b--\r\n");
        raw.into_bytes()
    }

    /// A plain message.
    fn plain(id: &str, subject: &str) -> Vec<u8> {
        format!("Message-ID: <{id}>\r\nFrom: a@example.com\r\nSubject: {subject}\r\n\r\nhello\r\n").into_bytes()
    }

    /// A core holding `messages` in an inbox, in order, none indexed yet.
    fn core_with(messages: &[Vec<u8>]) -> (tempfile::TempDir, Core) {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        for (uid, raw) in messages.iter().enumerate() {
            let location = Location { mailbox: inbox, uid: uid as u32 + 1, flags: Flags::default(), modseq: None };
            core.ingest(&location, raw).unwrap();
        }
        (dir, core)
    }

    /// How many messages a search finds.
    fn hits(core: &Core, query: &str) -> usize {
        core.search(query, 10, 0).unwrap().rows.len()
    }

    /// Messages still waiting for the keyword index.
    fn waiting(core: &Core) -> u64 {
        core.store().message_counts().unwrap().1
    }

    /// A PDF the busy parser could not read leaves its message waiting (but
    /// searchable by everything else) while the queue behind it moves on;
    /// it is not tried again while the parser stays busy, and is indexed
    /// with its text once the parser is free.
    #[test]
    fn a_busy_parser_defers_the_message_without_holding_up_the_queue() {
        let (_dir, core) =
            core_with(&[with_pdfs("1@x", "Quarterly numbers", 1), plain("2@x", "Lunch"), plain("3@x", "Dinner")]);
        let busy = AtomicBool::new(true);
        let calls = AtomicUsize::new(0);
        let extract = |_: &[u8], mime: &str, _: Option<&str>| {
            if mime != "application/pdf" {
                return Extraction::NoText;
            }
            calls.fetch_add(1, Ordering::SeqCst);
            if busy.load(Ordering::SeqCst) {
                Extraction::Busy
            } else {
                Extraction::Text("zebra revenue".to_string())
            }
        };
        let parser_busy = || busy.load(Ordering::SeqCst);

        let mut slices = 0;
        while core.index_pending_with(1, &extract, &parser_busy).unwrap() > 0 {
            slices += 1;
            assert!(slices < 10, "the queue does not spin");
        }
        assert_eq!(slices, 3, "the deferred message and both behind it");
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(waiting(&core), 1, "the deferred message still waits");
        assert_eq!(hits(&core, "lunch") + hits(&core, "dinner"), 2, "the queue behind it moved on");
        assert_eq!(hits(&core, "quarterly"), 1, "searchable without the PDF's text meanwhile");
        assert_eq!(hits(&core, "zebra"), 0);

        assert_eq!(core.index_pending_with(10, &extract, &parser_busy).unwrap(), 0, "not retried while busy");
        assert_eq!(calls.load(Ordering::SeqCst), 1);

        busy.store(false, Ordering::SeqCst);
        assert_eq!(core.index_pending_with(10, &extract, &parser_busy).unwrap(), 1, "retried once free");
        assert_eq!(core.index_pending_with(10, &extract, &parser_busy).unwrap(), 0);
        assert_eq!(waiting(&core), 0);
        assert_eq!(hits(&core, "zebra"), 1, "indexed with the PDF's text");
    }

    /// A PDF whose own parse overran is final: the message is indexed
    /// without its text and never tried again, also when a later PDF of the
    /// same message found the parser busy because of it.
    #[test]
    fn a_timed_out_parse_is_final() {
        let (_dir, core) = core_with(&[with_pdfs("1@x", "Hostile", 2), with_pdfs("2@x", "Next", 1)]);
        let calls = AtomicUsize::new(0);
        let extract = |_: &[u8], mime: &str, _: Option<&str>| {
            if mime != "application/pdf" {
                return Extraction::NoText;
            }
            match calls.fetch_add(1, Ordering::SeqCst) {
                0 => Extraction::TimedOut,
                _ => Extraction::Busy,
            }
        };
        let busy = || true;
        assert_eq!(core.index_pending_with(1, &extract, &busy).unwrap(), 1);
        assert_eq!(waiting(&core), 1, "the hostile one is done, the next one waits");
        assert_eq!(core.index_pending_with(10, &extract, &busy).unwrap(), 1, "deferred");
        assert_eq!(core.index_pending_with(10, &extract, &busy).unwrap(), 0);
        assert_eq!(calls.load(Ordering::SeqCst), 3, "the hostile message was parsed once");
        assert_eq!(hits(&core, "hostile"), 1);
    }

    /// Messages purged while the indexer holds them (here: their account is
    /// removed from inside the extractor, which runs between the read and
    /// the commit) are not in the index afterwards, and one whose row is
    /// already gone when the indexer reaches it is skipped without an error.
    #[test]
    fn messages_purged_while_being_indexed_stay_out_of_the_index() {
        let (_dir, core) = core_with(&[with_pdfs("1@x", "Secret plans", 1), with_pdfs("2@x", "More plans", 1)]);
        let account = core.store().accounts().unwrap()[0].id;
        let purged = AtomicBool::new(false);
        let extract = |_: &[u8], mime: &str, _: Option<&str>| {
            if mime != "application/pdf" {
                return Extraction::NoText;
            }
            if !purged.swap(true, Ordering::SeqCst) {
                assert_eq!(core.remove_account(account).unwrap(), 2);
            }
            Extraction::Text("zebra revenue".to_string())
        };
        assert_eq!(core.index_pending_with(10, &extract, &|| false).unwrap(), 2);
        assert!(purged.load(Ordering::SeqCst));
        assert!(!core.index.contains(1).unwrap() && !core.index.contains(2).unwrap(), "nothing came back");
        assert_eq!(core.index.len(), 0);
        assert_eq!(core.index_pending_with(10, &extract, &|| false).unwrap(), 0);
    }
}
