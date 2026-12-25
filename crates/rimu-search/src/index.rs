//! The on-disk keyword index: open, write and inspect.
//!
//! One Tantivy document per message, keyed by its [`DocId`]. Writes go to a
//! single writer and become visible to searches after [`SearchIndex::commit`].

use std::path::Path;
use std::sync::Mutex;

use anyhow::{Context, Result};
use rimu_model::{DocId, IndexDoc};
use tantivy::collector::Count;
use tantivy::directory::MmapDirectory;
use tantivy::index::SegmentComponent;
use tantivy::query::TermQuery;
use tantivy::schema::IndexRecordOption;
use tantivy::store::{Compressor, ZstdCompressor};
use tantivy::{Index, IndexReader, IndexSettings, IndexWriter, ReloadPolicy, Searcher, Term};

use crate::damage;
use crate::schema::{self, Fields};

/// Memory budget of the index writer. Tantivy flushes a segment when the
/// budget is used up, so this bounds indexing memory.
pub const WRITER_HEAP_BYTES: usize = 128 << 20;

/// The keyword index of one Rimu profile.
///
/// All methods take `&self`; the writer is behind a mutex, so the index can
/// be shared between the sync task (writes) and the UI (searches).
pub struct SearchIndex {
    /// Field handles.
    pub(crate) fields: Fields,
    /// The index itself, to make a new writer.
    index: Index,
    /// The single writer (holds Tantivy's directory lock); `None` after a
    /// failed write, until the next one.
    writer: Mutex<Option<IndexWriter>>,
    /// Reader, reloaded on every commit.
    reader: IndexReader,
    /// The index held no message when [`SearchIndex::open`] opened it.
    fresh: bool,
}

impl SearchIndex {
    /// Open the index in `dir`, creating the directory and index if missing.
    ///
    /// If the stored schema differs from the current one (after an upgrade),
    /// or the index is damaged (a file is missing, cut short or garbage), the
    /// directory is emptied and the index created anew;
    /// [`SearchIndex::is_fresh`] then reports that the caller must re-add
    /// every message. Acquires the writer lock, so only one process can open
    /// a directory at a time. Returns the opened index. A lock held by
    /// another process, missing permission, a full disk and the like are
    /// errors and leave the index as it is.
    pub fn open(dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(dir)?;
        match Self::open_existing(dir) {
            Ok(Some(index)) => return Ok(index),
            Ok(None) => {}
            Err(error) if damage::is_damage(&error) => {
                tracing::warn!(dir = %dir.display(), %error, "the search index is damaged, rebuilding");
            }
            Err(error) => return Err(error).context("opening the search index"),
        }
        damage::clear(dir).context("emptying the search index")?;
        Self::create(dir).context("creating the search index")
    }

    /// Open the index that is in `dir`.
    ///
    /// Returns `None` when there is none, or one with another schema, and
    /// Tantivy's error when it cannot be opened.
    fn open_existing(dir: &Path) -> tantivy::Result<Option<Self>> {
        let directory = MmapDirectory::open(dir)?;
        if !Index::exists(&directory)? {
            return Ok(None);
        }
        let index = Index::open(directory)?;
        let (schema, fields) = schema::build_schema();
        if index.schema() != schema {
            tracing::warn!(dir = %dir.display(), "search index schema changed, rebuilding");
            return Ok(None);
        }
        Self::with_index(index, fields).map(Some)
    }

    /// Create an empty index in `dir`, which holds none.
    ///
    /// Returns the opened index or Tantivy's error.
    fn create(dir: &Path) -> tantivy::Result<Self> {
        let (schema, fields) = schema::build_schema();
        let settings = IndexSettings {
            docstore_compression: Compressor::Zstd(ZstdCompressor::default()),
            ..IndexSettings::default()
        };
        let index = Index::builder().schema(schema).settings(settings).open_or_create(MmapDirectory::open(dir)?)?;
        Self::with_index(index, fields)
    }

    /// Open the writer and the reader of an index.
    ///
    /// Inputs: the index and its field handles. The writer comes first: with
    /// its lock no other process changes the files the reader opens. Returns
    /// the index ready for use, or Tantivy's error, among them that of a
    /// missing file with word positions, which Tantivy itself reads as an
    /// index without any (phrases would then match nothing).
    fn with_index(index: Index, fields: Fields) -> tantivy::Result<Self> {
        schema::register_analyzer(&index);
        let writer = index.writer(WRITER_HEAP_BYTES)?;
        for segment in index.searchable_segments()? {
            segment.open_read(SegmentComponent::Positions)?;
        }
        let reader: IndexReader = index.reader_builder().reload_policy(ReloadPolicy::Manual).try_into()?;
        let fresh = reader.searcher().num_docs() == 0;
        Ok(Self { fields, index, writer: Mutex::new(Some(writer)), reader, fresh })
    }

    /// Whether the index held no message when [`SearchIndex::open`] opened
    /// it: a new directory, a schema upgrade, a damaged index, or one of
    /// these whose messages were not queued again before the program ended.
    ///
    /// Returns true when the caller should queue every message for indexing.
    pub fn is_fresh(&self) -> bool {
        self.fresh
    }

    /// Change the index with its writer.
    ///
    /// Input: the change. A writer that failed is not used again: Tantivy's
    /// stops some of its threads then, and without them it takes documents
    /// and commits, reports no error and stores nothing. The next change gets
    /// a new one, which starts from the last commit. Returns what the change
    /// returns, or an error of it or of making the writer; whatever was
    /// queued since the last commit is then to be queued again.
    fn write<T>(&self, change: impl FnOnce(&mut IndexWriter) -> tantivy::Result<T>) -> Result<T> {
        let mut slot = self.writer.lock().map_err(|_| anyhow::anyhow!("index writer lock poisoned"))?;
        let mut writer = match slot.take() {
            Some(writer) => writer,
            None => self.index.writer(WRITER_HEAP_BYTES)?,
        };
        let changed = change(&mut writer)?;
        *slot = Some(writer);
        Ok(changed)
    }

    /// Queue `doc` for indexing, replacing any document with the same
    /// `doc_id`, so there is always at most one document per message.
    ///
    /// Visible to searches after [`SearchIndex::commit`]. Returns an error
    /// if the writer fails; everything since the last commit is then dropped.
    pub fn add(&self, doc: &IndexDoc) -> Result<()> {
        let tdoc = schema::to_tantivy(&self.fields, doc);
        self.write(|writer| {
            writer.delete_term(Term::from_field_u64(self.fields.doc_id, doc.doc_id));
            writer.add_document(tdoc).map(|_| ())
        })
    }

    /// Queue the removal of message `id` (a no-op if it is not indexed).
    ///
    /// Takes effect after [`SearchIndex::commit`]. Returns an error if the
    /// writer cannot be used.
    pub fn delete(&self, id: DocId) -> Result<()> {
        self.write(|writer| {
            writer.delete_term(Term::from_field_u64(self.fields.doc_id, id));
            Ok(())
        })
    }

    /// Commit queued writes durably and make them visible to searches.
    ///
    /// Returns an error if the commit or the reader reload fails; what was
    /// queued is dropped when the commit fails.
    pub fn commit(&self) -> Result<()> {
        self.write(|writer| writer.commit())?;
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

    /// The ids of the messages in the committed index, in no set order.
    ///
    /// Returns an error if the id column cannot be read.
    pub fn doc_ids(&self) -> Result<Vec<DocId>> {
        let mut found = Vec::new();
        for segment in self.searcher().segment_readers() {
            let ids = segment.fast_fields().u64(schema::DOC_ID_FIELD)?;
            found.extend(segment.doc_ids_alive().filter_map(|doc| ids.first(doc)));
        }
        Ok(found)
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
