//! The on-disk keyword index: open, write and inspect.
//!
//! One Tantivy document per message, keyed by its [`DocId`]. Writes go to a
//! single writer and become visible to searches after [`SearchIndex::commit`].

use std::path::Path;
use std::sync::{Mutex, MutexGuard};

use anyhow::{Context, Result};
use shide_model::{DocId, IndexDoc};
use tantivy::collector::Count;
use tantivy::directory::MmapDirectory;
use tantivy::query::TermQuery;
use tantivy::schema::IndexRecordOption;
use tantivy::store::{Compressor, ZstdCompressor};
use tantivy::{Index, IndexReader, IndexSettings, IndexWriter, ReloadPolicy, Searcher, Term};

use crate::schema::{self, Fields};

/// Memory budget of the index writer. Tantivy flushes a segment when the
/// budget is used up, so this bounds indexing memory.
pub const WRITER_HEAP_BYTES: usize = 128 << 20;

/// The keyword index of one Shide profile.
///
/// All methods take `&self`; the writer is behind a mutex, so the index can
/// be shared between the sync task (writes) and the UI (searches).
pub struct SearchIndex {
    /// Field handles.
    pub(crate) fields: Fields,
    /// The single writer (holds Tantivy's directory lock).
    writer: Mutex<IndexWriter>,
    /// Reader, reloaded on every commit.
    reader: IndexReader,
    /// The index was created empty by [`SearchIndex::open`].
    fresh: bool,
}

impl SearchIndex {
    /// Open the index in `dir`, creating the directory and index if missing.
    ///
    /// If the stored schema differs from the current one (after an upgrade),
    /// the directory is wiped and recreated; [`SearchIndex::is_fresh`] then
    /// reports that the caller must re-add every message. Acquires the
    /// writer lock, so only one process can open a directory at a time.
    /// Returns the opened index.
    pub fn open(dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(dir)?;
        let (schema, fields) = schema::build_schema();
        let existing = Index::open_in_dir(dir).ok();
        let (index, fresh) = match existing {
            Some(idx) if idx.schema() == schema => (idx, false),
            other => {
                if other.is_some() {
                    tracing::warn!(dir = %dir.display(), "search index schema changed, rebuilding");
                    std::fs::remove_dir_all(dir)?;
                    std::fs::create_dir_all(dir)?;
                }
                let settings = IndexSettings {
                    docstore_compression: Compressor::Zstd(ZstdCompressor::default()),
                    ..IndexSettings::default()
                };
                let idx = Index::builder()
                    .schema(schema)
                    .settings(settings)
                    .open_or_create(MmapDirectory::open(dir).context("opening index directory")?)?;
                (idx, true)
            }
        };
        schema::register_analyzer(&index);
        let writer = index.writer(WRITER_HEAP_BYTES).context("acquiring the index writer lock")?;
        let reader = index.reader_builder().reload_policy(ReloadPolicy::Manual).try_into()?;
        Ok(Self { fields, writer: Mutex::new(writer), reader, fresh })
    }

    /// Whether [`SearchIndex::open`] created the index empty (new directory
    /// or schema upgrade).
    ///
    /// Returns true when the caller should queue every message for indexing.
    pub fn is_fresh(&self) -> bool {
        self.fresh
    }

    /// Lock the writer.
    ///
    /// Returns the guard; a poisoned lock is an error.
    fn writer(&self) -> Result<MutexGuard<'_, IndexWriter>> {
        self.writer.lock().map_err(|_| anyhow::anyhow!("index writer lock poisoned"))
    }

    /// Queue `doc` for indexing, replacing any document with the same
    /// `doc_id`, so there is always at most one document per message.
    ///
    /// Visible to searches after [`SearchIndex::commit`]. Returns an error
    /// if the writer fails.
    pub fn add(&self, doc: &IndexDoc) -> Result<()> {
        let tdoc = schema::to_tantivy(&self.fields, doc);
        let writer = self.writer()?;
        writer.delete_term(Term::from_field_u64(self.fields.doc_id, doc.doc_id));
        writer.add_document(tdoc)?;
        Ok(())
    }

    /// Queue the removal of message `id` (a no-op if it is not indexed).
    ///
    /// Takes effect after [`SearchIndex::commit`]. Returns an error if the
    /// writer lock is poisoned.
    pub fn delete(&self, id: DocId) -> Result<()> {
        self.writer()?.delete_term(Term::from_field_u64(self.fields.doc_id, id));
        Ok(())
    }

    /// Commit queued writes durably and make them visible to searches.
    ///
    /// Returns an error if the commit or the reader reload fails.
    pub fn commit(&self) -> Result<()> {
        self.writer()?.commit()?;
        self.reader.reload()?;
        Ok(())
    }

    /// A searcher over the last committed state.
    ///
    /// Returns a point-in-time [`Searcher`].
    pub(crate) fn searcher(&self) -> Searcher {
        self.reader.searcher()
    }

    /// Whether message `id` is in the committed index.
    ///
    /// Returns true if a live document with that `doc_id` exists.
    pub fn contains(&self, id: DocId) -> Result<bool> {
        let q = TermQuery::new(Term::from_field_u64(self.fields.doc_id, id), IndexRecordOption::Basic);
        Ok(self.searcher().search(&q, &Count)? > 0)
    }

    /// Number of messages in the committed index.
    ///
    /// Returns the count of live documents.
    pub fn len(&self) -> u64 {
        self.searcher().num_docs()
    }

    /// Whether the committed index has no messages.
    ///
    /// Returns true when [`SearchIndex::len`] is zero.
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}
